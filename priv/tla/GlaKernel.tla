----------------------------- MODULE GlaKernel -----------------------------
(* The hand-written runtime: processes, mailboxes, the GenServer loop,     *)
(* call/cast/reply, exits. It is the same for every scenario.              *)
(*                                                                         *)
(* GlaCode is the generated (or, in step 0, hand-written) module holding   *)
(* the compiled callbacks and client code. It must define:                 *)
(*   Procs, Servers, Clients      sets of process ids (model values)       *)
(*   Resolve(term)                pid/name term -> process id or NoProc    *)
(*   InitFrame(p)                 initial frame of p                       *)
(*   Step(self, pc, env, r)       run segment pc; r is the resumed value   *)
(*   HandleCall(p, req, from, s)  outcome of the callback                  *)
(*   HandleCast(p, req, s)                                                 *)
(*   HandleInfo(p, msg, s)                                                 *)
(*                                                                         *)
(* Delivery assumption: one arrival-ordered mailbox per receiver, enqueue  *)
(* at send time (on-heap queues, one node). Each action enqueues at most   *)
(* one message.                                                            *)
EXTENDS GlaCode

CONSTANT MaxMailbox

VARIABLES
  status,   \* [alive |-> TRUE] or [alive |-> FALSE, reason |-> term]
  st,       \* behaviour state; installed when a callback returns
  frame,    \* [pc, env, wait, ctx]: where the process is in its code
  mbox,     \* messages in arrival order
  result,   \* return value of a finished client
  refc,     \* per-process reference counter
  halt,     \* <<>> or why exploration stopped (overflow / unsupported)
  last      \* what the last action did; for traces only, not in the VIEW

vars == <<status, st, frame, mbox, result, refc, halt, last>>
view == <<status, st, frame, mbox, result, refc, halt>>

NoProc  == "noproc"
NoneT   == TAtom("$none")
NoWait  == [w |-> FALSE]
NoEnv   == <<>>
IdleFrame == [pc |-> "idle", env |-> NoEnv, wait |-> NoWait, ctx |-> [k |-> "none"]]
DoneFrame == [pc |-> "done", env |-> NoEnv, wait |-> NoWait, ctx |-> [k |-> "none"]]
DeadFrame == [pc |-> "exited", env |-> NoEnv, wait |-> NoWait, ctx |-> [k |-> "none"]]

Alive(p) == status[p].alive

-----------------------------------------------------------------------------
(* Selective receive: first message, oldest first, that satisfies Pred.    *)
FirstMatchIdx(q, Pred(_)) ==
  LET m == {i \in 1..Len(q) : Pred(q[i])}
  IN  IF m = {} THEN 0 ELSE CHOOSE i \in m : \A j \in m : i <= j
RemoveAt(q, i) == SubSeq(q, 1, i - 1) \o SubSeq(q, i + 1, Len(q))

IsReplyFor(m, ref) == m.k = "reply" /\ m.ref = ref
ReplyIdx(p) == LET ref == frame[p].wait.ref
               IN  FirstMatchIdx(mbox[p], LAMBDA m : IsReplyFor(m, ref))

-----------------------------------------------------------------------------
(* Applying an outcome. mb is the mailbox function after the triggering    *)
(* message (if any) was removed; ctx says what the process was running.    *)

Brief(o) ==
  CASE o.tag = "ret"   -> <<"ret", o.val>>
    [] o.tag = "exit"  -> <<"exit", o.reason>>
    [] o.tag = "call"  -> <<"call", o.to, o.req>>
    [] o.tag = "cast"  -> <<"cast", o.to, o.req>>
    [] o.tag = "send"  -> <<"send", o.to, o.msg>>
    [] o.tag = "reply" -> <<"reply", o.from, o.val>>
    [] OTHER           -> <<"unsupported", o.id>>

Halt(h, lst) ==
  /\ halt' = h
  /\ last' = lst
  /\ UNCHANGED <<status, st, frame, mbox, result, refc>>

DoExit(p, reason, mb, lst) ==
  /\ status' = [status EXCEPT ![p] = [alive |-> FALSE, reason |-> reason]]
  /\ frame'  = [frame EXCEPT ![p] = DeadFrame]
  /\ mbox'   = [mb EXCEPT ![p] = <<>>]
  /\ last'   = lst
  /\ UNCHANGED <<st, result, refc, halt>>

(* Enqueue m for q, then set p's frame and state. A full mailbox stops the *)
(* exploration (inconclusive); it never blocks or drops.                   *)
EnqThen(p, q, m, mb, fr, s, lst) ==
  IF Len(mb[q]) >= MaxMailbox
  THEN Halt(<<"overflow", "mailbox", q>>, lst)
  ELSE /\ mbox'  = [mb EXCEPT ![q] = Append(@, m)]
       /\ frame' = [frame EXCEPT ![p] = fr]
       /\ st'    = [st EXCEPT ![p] = s]
       /\ last'  = lst
       /\ UNCHANGED <<status, result, refc, halt>>

(* No enqueue: only p's frame and state change. *)
Local(p, mb, fr, s, lst) ==
  /\ mbox'  = mb
  /\ frame' = [frame EXCEPT ![p] = fr]
  /\ st'    = [st EXCEPT ![p] = s]
  /\ last'  = lst
  /\ UNCHANGED <<status, result, refc, halt>>

Continue(o, ctx) == [pc |-> o.k, env |-> o.env, wait |-> NoWait, ctx |-> ctx]

(* A message for a process that is dead or unknown is dropped. *)
SendOrDrop(p, q, m, mb, fr, lst) ==
  IF q = NoProc \/ ~Alive(q)
  THEN Local(p, mb, fr, st[p], lst)
  ELSE EnqThen(p, q, m, mb, fr, st[p], lst)

IsStop(v, n) == IsTup(v, n) /\ Elem(v, 1) = TAtom("stop")

(* What a callback's return value means, per kind of callback. *)
Return(p, v, mb, ctx, lst) ==
  CASE ctx.k = "script" ->
         /\ result' = [result EXCEPT ![p] = v]
         /\ frame'  = [frame EXCEPT ![p] = DoneFrame]
         /\ mbox'   = mb
         /\ last'   = lst
         /\ UNCHANGED <<status, st, refc, halt>>
    [] ctx.k = "init" ->
         IF IsTup(v, 2) /\ Elem(v, 1) = TAtom("ok")
         THEN Local(p, mb, IdleFrame, Elem(v, 2), lst)
         ELSE IF IsStop(v, 2) THEN DoExit(p, Elem(v, 2), mb, lst)
         ELSE DoExit(p, TTup(<<TAtom("bad_return_value"), v>>), mb, lst)
    [] ctx.k = "call" ->
         IF IsTup(v, 3) /\ Elem(v, 1) = TAtom("reply")
         THEN IF Alive(ctx.from)
              THEN EnqThen(p, ctx.from,
                           [k |-> "reply", ref |-> ctx.ref, val |-> Elem(v, 2)],
                           mb, IdleFrame, Elem(v, 3), lst)
              ELSE Local(p, mb, IdleFrame, Elem(v, 3), lst)
         ELSE IF IsTup(v, 2) /\ Elem(v, 1) = TAtom("noreply")
         THEN Local(p, mb, IdleFrame, Elem(v, 2), lst)
         ELSE IF IsStop(v, 3) THEN DoExit(p, Elem(v, 2), mb, lst)
         ELSE DoExit(p, TTup(<<TAtom("bad_return_value"), v>>), mb, lst)
    [] OTHER ->   \* cast, info
         IF IsTup(v, 2) /\ Elem(v, 1) = TAtom("noreply")
         THEN Local(p, mb, IdleFrame, Elem(v, 2), lst)
         ELSE IF IsStop(v, 3) THEN DoExit(p, Elem(v, 2), mb, lst)
         ELSE DoExit(p, TTup(<<TAtom("bad_return_value"), v>>), mb, lst)

Apply(p, o, mb, ctx, lst) ==
  CASE o.tag = "unsupported" -> Halt(<<"unsupported", o.id>>, lst)
    [] o.tag = "exit" ->
         IF o.reason = IntOverflow
         THEN Halt(<<"overflow", "integer", p>>, lst)
         ELSE DoExit(p, o.reason, mb, lst)
    [] o.tag = "ret" -> Return(p, o.val, mb, ctx, lst)
    [] o.tag = "call" ->
         LET q   == Resolve(o.to)
             ref == <<p, refc[p]>>
         IN  IF q = NoProc THEN DoExit(p, TAtom("noproc"), mb, lst)
             ELSE IF q = p THEN DoExit(p, TAtom("calling_self"), mb, lst)
             ELSE IF ~Alive(q) THEN DoExit(p, TAtom("noproc"), mb, lst)
             ELSE IF Len(mb[q]) >= MaxMailbox
             THEN Halt(<<"overflow", "mailbox", q>>, lst)
             ELSE /\ mbox'  = [mb EXCEPT ![q] =
                                 Append(@, [k |-> "call", from |-> p,
                                            ref |-> ref, req |-> o.req])]
                  /\ refc'  = [refc EXCEPT ![p] = @ + 1]
                  /\ frame' = [frame EXCEPT ![p] =
                                 [pc |-> o.k, env |-> o.env, ctx |-> ctx,
                                  wait |-> [w |-> TRUE, ref |-> ref, to |-> q]]]
                  /\ last'  = lst
                  /\ UNCHANGED <<status, st, result, halt>>
    [] o.tag = "cast" ->
         SendOrDrop(p, Resolve(o.to), [k |-> "cast", req |-> o.req],
                    mb, Continue(o, ctx), lst)
    [] o.tag = "send" ->
         SendOrDrop(p, Resolve(o.to), [k |-> "info", msg |-> o.msg],
                    mb, Continue(o, ctx), lst)
    [] o.tag = "reply" ->   \* GenServer.reply(from, value), from = {pid, ref}
         IF IsTup(o.from, 2) /\ IsPid(Elem(o.from, 1)) /\ IsRef(Elem(o.from, 2))
         THEN SendOrDrop(p, Resolve(Elem(o.from, 1)),
                         [k |-> "reply", ref |-> RefOf(Elem(o.from, 2)), val |-> o.val],
                         mb, Continue(o, ctx), lst)
         ELSE DoExit(p, TAtom("badarg"), mb, lst)

-----------------------------------------------------------------------------
(* Actions *)

Init ==
  /\ status = [p \in Procs |-> [alive |-> TRUE]]
  /\ st     = [p \in Procs |-> NoneT]
  /\ frame  = [p \in Procs |-> InitFrame(p)]
  /\ mbox   = [p \in Procs |-> <<>>]
  /\ result = [p \in Procs |-> NoneT]
  /\ refc   = [p \in Procs |-> 0]
  /\ halt   = <<>>
  /\ last   = [act |-> "init"]

(* Run the next segment of a process that is neither idle nor waiting. *)
Run(p) ==
  /\ halt = <<>> /\ Alive(p)
  /\ frame[p].pc \notin {"idle", "done", "exited"}
  /\ ~frame[p].wait.w
  /\ LET o == Step(p, frame[p].pc, frame[p].env, TAtom("ok"))
     IN  Apply(p, o, mbox, frame[p].ctx,
               [act |-> "run", p |-> p, in |-> <<>>, out |-> Brief(o), loc |-> o.loc])

(* GenServer loop: take the oldest message and dispatch it. *)
Receive(p) ==
  /\ halt = <<>> /\ Alive(p)
  /\ p \in Servers /\ frame[p].pc = "idle" /\ mbox[p] # <<>>
  /\ LET m   == Head(mbox[p])
         mb  == [mbox EXCEPT ![p] = Tail(@)]
         o   == CASE m.k = "call" ->
                       HandleCall(p, m.req,
                                  TTup(<<TPid(m.from), TRef(m.ref[1], m.ref[2])>>), st[p])
                  [] m.k = "cast" -> HandleCast(p, m.req, st[p])
                  [] m.k = "info" -> HandleInfo(p, m.msg, st[p])
                  [] OTHER ->   \* a stray reply reaches handle_info as {ref, value}
                       HandleInfo(p, TTup(<<TRef(m.ref[1], m.ref[2]), m.val>>), st[p])
         ctx == CASE m.k = "call" -> [k |-> "call", from |-> m.from, ref |-> m.ref]
                  [] m.k = "cast" -> [k |-> "cast"]
                  [] OTHER        -> [k |-> "info"]
     IN  Apply(p, o, mb, ctx,
               [act |-> "recv", p |-> p, in |-> m, out |-> Brief(o), loc |-> o.loc])

(* A waiting caller takes its reply, leaving other messages queued. *)
Resume(p) ==
  /\ halt = <<>> /\ Alive(p)
  /\ frame[p].wait.w
  /\ LET i == ReplyIdx(p)
     IN  /\ i > 0
         /\ LET m == mbox[p][i]
                o == Step(p, frame[p].pc, frame[p].env, m.val)
            IN  Apply(p, o, [mbox EXCEPT ![p] = RemoveAt(@, i)], frame[p].ctx,
                      [act |-> "resume", p |-> p, in |-> m, out |-> Brief(o), loc |-> o.loc])

(* The callee died before replying: the caller exits with its reason. *)
CallerDown(p) ==
  /\ halt = <<>> /\ Alive(p)
  /\ frame[p].wait.w
  /\ ~Alive(frame[p].wait.to)
  /\ ReplyIdx(p) = 0
  /\ LET r == TTup(<<TAtom("down"), status[frame[p].wait.to].reason>>)
     IN  DoExit(p, r, mbox,
                [act |-> "down", p |-> p, in |-> <<>>, out |-> <<"exit", r>>, loc |-> ""])

(* Legitimate quiescence: nobody has anything left to do. *)
Quiet(p) ==
  \/ ~Alive(p)
  \/ p \in Clients /\ frame[p].pc = "done"
  \/ p \in Servers /\ frame[p].pc = "idle" /\ mbox[p] = <<>>
Terminal == \A p \in Procs : Quiet(p)

(* Explicit self-loop so that TLC's deadlock check reports only states     *)
(* that are stuck without being finished or halted.                        *)
Stutter == (Terminal \/ halt # <<>>) /\ UNCHANGED vars

Next ==
  \/ \E p \in Procs : Run(p) \/ Receive(p) \/ Resume(p) \/ CallerDown(p)
  \/ Stutter

-----------------------------------------------------------------------------
(* Generic properties *)

(* Violated when a bound was exceeded or unsupported code was reached.     *)
(* The runner reports that as inconclusive / unsupported, not as a bug.    *)
GlaNoHalt == halt = <<>>

NormalExit(r) == r \in {TAtom("normal"), TAtom("shutdown")}
NoCrash == \A p \in Procs : Alive(p) \/ NormalExit(status[p].reason)

(* p is truly blocked on q: waiting, and its reply has not arrived yet.    *)
(* Valid as a deadlock criterion only without deferred replies.            *)
WaitsOn(p) == IF Alive(p) /\ frame[p].wait.w /\ ReplyIdx(p) = 0
              THEN {frame[p].wait.to} ELSE {}
RECURSIVE WaitReach(_, _)
WaitReach(S, n) == IF n = 0 THEN S
                   ELSE WaitReach(S \cup UNION {WaitsOn(q) : q \in S}, n - 1)
NoWaitCycle == \A p \in Procs : p \notin WaitReach(WaitsOn(p), Cardinality(Procs))

(* For the vacuity probe: this must be reachable, i.e. the invariant       *)
(* GlaNotSuccess must be VIOLATED in a separate run.                       *)
SuccessTerminal ==
  /\ halt = <<>>
  /\ Terminal
  /\ \A p \in Procs : Alive(p)
  /\ \A p \in Clients : frame[p].pc = "done"
GlaNotSuccess == ~SuccessTerminal

-----------------------------------------------------------------------------
(* Observations for user properties. Properties may use these and nothing  *)
(* else: the folding of steps is only valid for these observations.        *)
Done(p)     == frame[p].pc = "done"
Result(p)   == result[p]
State(p)    == st[p]
=============================================================================
