----------------------------- MODULE GlaKernel -----------------------------
(* The hand-written runtime: processes, mailboxes, the GenServer loop,     *)
(* call/cast/reply, exits. It is the same for every scenario.              *)
(*                                                                         *)
(* GlaCode is the generated (or, in step 0, hand-written) module holding   *)
(* the compiled callbacks and client code. It must define:                 *)
(*   Procs, Servers, Clients      sets of process ids (model values)       *)
(*   Resolve(term)                pid/name term -> process id or NoProc    *)
(*   InitFrame(p)                 initial frame of p                       *)
(*   Step(self, pc, env, r, h)    run segment pc; r is the resumed value,  *)
(*                                h the process's heap                     *)
(*   HandleCall(p, req, from, s, h)  outcome of the callback               *)
(*   HandleCast(p, req, s, h)                                              *)
(*   HandleInfo(p, msg, s, h)                                              *)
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
  heap,     \* private ETS tables of each process
  halt,     \* <<>> or why exploration stopped (overflow / unsupported)
  last      \* what the last action did; for traces only, not in the VIEW

vars == <<status, st, frame, mbox, result, refc, heap, halt, last>>
view == <<status, st, frame, mbox, result, refc, heap, halt>>

(* Calls into the generated code go through an operator PARAMETER. At      *)
(* startup TLC computes a "level" for every definition without parameters  *)
(* (Next, the invariants) by walking, without memoising, into everything   *)
(* it calls; through a parameter it does not look, which keeps that walk   *)
(* out of the generated code. Without this, startup time grows             *)
(* exponentially with the size of the compiled program.                    *)
Via4(Op(_, _, _, _), g1, g2, g3, g4)        == Op(g1, g2, g3, g4)
Via5(Op(_, _, _, _, _), g1, g2, g3, g4, g5) == Op(g1, g2, g3, g4, g5)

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
    [] o.tag = "choose" -> <<"choose", o.opts>>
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

IsTagged(v, n, tag) == IsTup(v, n) /\ Elem(v, 1) = TAtom(tag)

(* Exit and commit the state the callback returned with {:stop, ...}. *)
DoStop(p, reason, s, mb, lst) ==
  /\ status' = [status EXCEPT ![p] = [alive |-> FALSE, reason |-> reason]]
  /\ frame'  = [frame EXCEPT ![p] = DeadFrame]
  /\ mbox'   = [mb EXCEPT ![p] = <<>>]
  /\ st'     = [st EXCEPT ![p] = s]
  /\ last'   = lst
  /\ UNCHANGED <<result, refc, halt>>

(* Return forms OTP accepts but this kernel does not implement. They stop  *)
(* the check as "unsupported"; they are never reported as a crash.         *)
NotModelled(lst) ==
  Halt(<<"unsupported",
         "a callback returned a timeout, :hibernate or {:continue, _}; these return forms are not modelled">>,
       lst)

BadReturn(p, v, mb, lst) == DoExit(p, TTup(<<TAtom("bad_return_value"), v>>), mb, lst)

(* What a callback's return value means, per kind of callback. *)
Return(p, v, mb, ctx, lst) ==
  CASE ctx.k = "script" ->
         /\ result' = [result EXCEPT ![p] = v]
         /\ frame'  = [frame EXCEPT ![p] = DoneFrame]
         /\ mbox'   = mb
         /\ last'   = lst
         /\ UNCHANGED <<status, st, refc, halt>>
    [] ctx.k = "init" ->
         IF IsTagged(v, 2, "ok") THEN Local(p, mb, IdleFrame, Elem(v, 2), lst)
         ELSE IF IsTagged(v, 3, "ok") THEN NotModelled(lst)
         ELSE IF IsTagged(v, 2, "stop") THEN DoExit(p, Elem(v, 2), mb, lst)
         ELSE IF v = TAtom("ignore") THEN DoExit(p, TAtom("normal"), mb, lst)
         ELSE BadReturn(p, v, mb, lst)
    [] ctx.k = "call" ->
         IF IsTagged(v, 3, "reply")
         THEN IF Alive(ctx.from)
              THEN EnqThen(p, ctx.from,
                           [k |-> "reply", ref |-> ctx.ref, val |-> Elem(v, 2)],
                           mb, IdleFrame, Elem(v, 3), lst)
              ELSE Local(p, mb, IdleFrame, Elem(v, 3), lst)
         ELSE IF IsTagged(v, 2, "noreply") THEN Local(p, mb, IdleFrame, Elem(v, 2), lst)
         ELSE IF IsTagged(v, 4, "reply") \/ IsTagged(v, 3, "noreply") THEN NotModelled(lst)
         ELSE IF IsTagged(v, 4, "stop")   \* {:stop, reason, reply, state}
         THEN IF ~Alive(ctx.from) THEN DoStop(p, Elem(v, 2), Elem(v, 4), mb, lst)
              ELSE IF Len(mb[ctx.from]) >= MaxMailbox
              THEN Halt(<<"overflow", "mailbox", ctx.from>>, lst)
              ELSE DoStop(p, Elem(v, 2), Elem(v, 4),
                          [mb EXCEPT ![ctx.from] =
                             Append(@, [k |-> "reply", ref |-> ctx.ref, val |-> Elem(v, 3)])],
                          lst)
         ELSE IF IsTagged(v, 3, "stop") THEN DoStop(p, Elem(v, 2), Elem(v, 3), mb, lst)
         ELSE BadReturn(p, v, mb, lst)
    [] OTHER ->   \* cast, info
         IF IsTagged(v, 2, "noreply") THEN Local(p, mb, IdleFrame, Elem(v, 2), lst)
         ELSE IF IsTagged(v, 3, "noreply") THEN NotModelled(lst)
         ELSE IF IsTagged(v, 3, "stop") THEN DoStop(p, Elem(v, 2), Elem(v, 3), mb, lst)
         ELSE BadReturn(p, v, mb, lst)

ApplyOutcome(p, o, mb, ctx, lst) ==
  CASE o.tag = "unsupported" -> Halt(<<"unsupported", o.id>>, lst)
    [] o.tag = "exit" ->
         IF o.reason = IntOverflow
         THEN Halt(<<"overflow", "integer", p>>, lst)
         ELSE IF IsUnsupported(o.reason)   \* raised inside a function or closure
         THEN Halt(<<"unsupported", IntOf(Elem(o.reason, 2))>>, lst)
         ELSE DoExit(p, o.reason, mb, lst)
    [] o.tag = "ret" -> Return(p, o.val, mb, ctx, lst)
    [] o.tag = "choose" ->
         \* One successor per option. The continuation reads the chosen
         \* value from the field gla_choice of its environment.
         IF ~IsList(o.opts) \/ o.opts.l = <<>> THEN DoExit(p, TAtom("badarg"), mb, lst)
         ELSE \E i \in 1..Len(o.opts.l) :
                Local(p, mb,
                      [pc |-> o.k, wait |-> NoWait, ctx |-> ctx,
                       env |-> [x \in DOMAIN o.env \cup {"gla_choice"} |->
                                  IF x = "gla_choice" THEN o.opts.l[i] ELSE o.env[x]]],
                      st[p], [lst EXCEPT !.out = <<"chose", o.opts.l[i]>>])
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
         \* send/2 raises badarg for a name that is not registered (a dead
         \* process's name is gone too) and for anything that is not a pid
         \* or a name. A dead pid is fine: the message is dropped.
         LET q == Resolve(o.to)
         IN  IF ~IsPid(o.to) /\ ~IsAtom(o.to)
             THEN DoExit(p, TAtom("badarg"), mb, lst)
             ELSE IF IsAtom(o.to) /\ (q = NoProc \/ ~Alive(q))
             THEN DoExit(p, TAtom("badarg"), mb, lst)
             ELSE SendOrDrop(p, q, [k |-> "info", msg |-> o.msg],
                             mb, Continue(o, ctx), lst)
    [] o.tag = "reply" ->   \* GenServer.reply(from, value), from = {pid, ref}
         IF IsTup(o.from, 2) /\ IsPid(Elem(o.from, 1)) /\ IsRef(Elem(o.from, 2))
         THEN SendOrDrop(p, Resolve(Elem(o.from, 1)),
                         [k |-> "reply", ref |-> RefOf(Elem(o.from, 2)), val |-> o.val],
                         mb, Continue(o, ctx), lst)
         ELSE DoExit(p, TAtom("badarg"), mb, lst)

(* What a step sees of the heaps: the process's own tables, and the NAMES   *)
(* of the named tables of the other processes. Their contents are not      *)
(* visible, so using one stops the check as unsupported; creating a table  *)
(* under a name that is taken fails as it does on the BEAM.                *)
HeapOf(p) ==
  [next |-> heap[p].next, tabs |-> heap[p].tabs,
   foreign |-> {t \in UNION {DOMAIN heap[q].tabs : q \in Procs \ {p}} : Is(t, "a")}]

(* The heap the step left behind becomes the process's heap. A process    *)
(* that died loses its tables.                                             *)
Apply(p, o, mb, ctx, lst) ==
  /\ ApplyOutcome(p, o, mb, ctx, lst)
  /\ heap' = [heap EXCEPT ![p] =
                IF ~status'[p].alive THEN EmptyHeap
                ELSE IF o.tag \in {"exit", "unsupported"} THEN heap[p]
                ELSE [next |-> o.h.next, tabs |-> o.h.tabs]]

-----------------------------------------------------------------------------
(* Actions *)

Init ==
  /\ status = [p \in Procs |-> [alive |-> TRUE]]
  /\ st     = [p \in Procs |-> NoneT]
  /\ frame  = [p \in Procs |-> InitFrame(p)]
  /\ mbox   = [p \in Procs |-> <<>>]
  /\ result = [p \in Procs |-> NoneT]
  /\ refc   = [p \in Procs |-> 0]
  /\ heap   = [p \in Procs |-> EmptyHeap]
  /\ halt   = <<>>
  /\ last   = [act |-> "init"]

(* Run the next segment of a process that is neither idle nor waiting. *)
Run(p) ==
  /\ halt = <<>> /\ Alive(p)
  /\ frame[p].pc \notin {"idle", "done", "exited"}
  /\ ~frame[p].wait.w
  \* The outcome is bound by ranging over a singleton set rather than with
  \* LET, so that TLC holds it as a value (see bind_result in the compiler).
  /\ \E o \in {Via5(Step, p, frame[p].pc, frame[p].env, TAtom("ok"), HeapOf(p))} :
       Apply(p, o, mbox, frame[p].ctx,
             [act |-> "run", p |-> p, in |-> <<>>, out |-> Brief(o), loc |-> o.loc])

(* GenServer loop: take the oldest message and dispatch it. *)
Receive(p) ==
  /\ halt = <<>> /\ Alive(p)
  /\ p \in Servers /\ frame[p].pc = "idle" /\ mbox[p] # <<>>
  /\ LET m   == Head(mbox[p])
         mb  == [mbox EXCEPT ![p] = Tail(@)]
         ctx == CASE m.k = "call" -> [k |-> "call", from |-> m.from, ref |-> m.ref]
                  [] m.k = "cast" -> [k |-> "cast"]
                  [] OTHER        -> [k |-> "info"]
     IN  \E o \in {CASE m.k = "call" ->
                         Via5(HandleCall, p, m.req,
                              TTup(<<TPid(m.from), TRef(m.ref[1], m.ref[2])>>),
                              st[p], HeapOf(p))
                    [] m.k = "cast" -> Via4(HandleCast, p, m.req, st[p], HeapOf(p))
                    [] m.k = "info" -> Via4(HandleInfo, p, m.msg, st[p], HeapOf(p))
                    [] OTHER ->   \* a stray reply reaches handle_info as {ref, value}
                         Via4(HandleInfo, p, TTup(<<TRef(m.ref[1], m.ref[2]), m.val>>),
                              st[p], HeapOf(p))} :
           Apply(p, o, mb, ctx,
                 [act |-> "recv", p |-> p, in |-> m, out |-> Brief(o), loc |-> o.loc])

(* A waiting caller takes its reply, leaving other messages queued. *)
Resume(p) ==
  /\ halt = <<>> /\ Alive(p)
  /\ frame[p].wait.w
  /\ LET i == ReplyIdx(p)
     IN  /\ i > 0
         /\ LET m == mbox[p][i]
            IN  \E o \in {Via5(Step, p, frame[p].pc, frame[p].env, m.val, HeapOf(p))} :
                  Apply(p, o, [mbox EXCEPT ![p] = RemoveAt(@, i)], frame[p].ctx,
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
  /\ heap' = [heap EXCEPT ![p] = EmptyHeap]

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

(* p is blocked on q: p waits, its reply has not arrived, and q still owes *)
(* it, i.e. the request is queued at q or q is inside the callback for it. *)
(* If q returned {:noreply, _} the reply token is somewhere else and there *)
(* is no edge. The runner switches this invariant off altogether when the  *)
(* program uses GenServer.reply/2, because a token can also be handed to a *)
(* third process while the callback is still running.                      *)
Owes(q, ref) ==
  \/ \E i \in 1..Len(mbox[q]) : mbox[q][i].k = "call" /\ mbox[q][i].ref = ref
  \/ frame[q].ctx.k = "call" /\ frame[q].ctx.ref = ref
WaitsOn(p) ==
  IF /\ Alive(p) /\ frame[p].wait.w /\ ReplyIdx(p) = 0
     /\ Alive(frame[p].wait.to) /\ Owes(frame[p].wait.to, frame[p].wait.ref)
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
  /\ \A p \in Procs : Alive(p) \/ NormalExit(status[p].reason)
  /\ \A p \in Clients : frame[p].pc = "done"
GlaNotSuccess == ~SuccessTerminal

-----------------------------------------------------------------------------
(* Observations for user properties. Properties may use these and nothing  *)
(* else: the folding of steps is only valid for these observations.        *)
Done(p)     == frame[p].pc = "done"
Result(p)   == result[p]
State(p)    == st[p]
=============================================================================
