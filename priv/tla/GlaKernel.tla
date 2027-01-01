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
(*   Statems                      the gen_statem processes                 *)
(*   HandleEvent(p, type, content, state, data, h)  their callback         *)
(*   StartMods, TermMods          the modules started as GenServers during *)
(*                                the run; those with a terminate/2        *)
(*   Spares                       a sequence of processes that are not     *)
(*                                there at the start: what spawn uses      *)
(*   RecvMatch(self, pc, env, m, h)  does the receive that continues at    *)
(*                                pc accept the message term m?            *)
(*                                                                         *)
(* Delivery assumption: one arrival-ordered mailbox per receiver, enqueue  *)
(* at send time (on-heap queues, one node). Each action enqueues at most   *)
(* one message.                                                            *)
EXTENDS GlaCode

CONSTANTS MaxMailbox,
          MaxTimerFires,   \* how many timers may fire in one behaviour
          MaxStack,        \* how many return frames a process may have
          MaxCallTimeouts  \* how many calls may time out in one behaviour

VARIABLES
  status,   \* [alive |-> TRUE] or [alive |-> FALSE, reason |-> term]
  st,       \* behaviour state; installed when a callback returns
  frame,    \* [pc, env, wait, ctx]: where the process is in its code
  mbox,     \* messages in arrival order
  result,   \* return value of a finished client
  refc,     \* per-process reference counter
  heap,     \* private ETS tables of each process
  sys,      \* links, monitors, trap_exit flags, timers (see SysInit)
  halt,     \* <<>> or why exploration stopped (overflow / unsupported)
  pgNet,     \* per-scope membership view and incoming updates, per node they come from
             \* (pg_meet: what the scopes know of each other; pg_hollow:
             \* groups with nobody in them, OTP 29; PgNext, PgTakes)
  lifecycle, \* optional start and exit events
  gla_turn,  \* node_steps: how many steps in a row were taken before all others
  gla_doze,  \* node_steps: the sleeps begun before all others, to be looked at again (GlaDozeOk)
  gla_far,   \* node_steps: a step told other nodes something before all others (GlaFarOk)
  last      \* what the last action did; for traces, not in the VIEW: a
            \* check that reads it needs a view that keeps its answer (step 216)

vars == <<status, st, frame, mbox, result, refc, heap, sys, halt, pgNet, lifecycle, last>>

\* (no term: a state, a result, a name or a time of the program can be any
\* atom. GlaPlus.TLC.Value reads it as :"$none".)
NoneT == [gla_none |-> TRUE]
NoValues == [p \in Procs |-> NoneT]
EmptyHeaps == [p \in Procs |-> EmptyHeap]
\* With spawns or distribution the mailboxes, reference counters and
\* system record rarely stay at their defaults. Skip the extra tests.
GlaStaticLocal == Spares = <<>> /\ GlaNodes = {}
GlaAllUp == [p \in Procs |-> [alive |-> TRUE]]
GlaNoMail == [p \in Procs |-> <<>>]
GlaNoRefs == [p \in Procs |-> 0]

(* Calls into the generated code go through an operator PARAMETER. At      *)
(* startup TLC computes a "level" for every definition without parameters  *)
(* (Next, the invariants) by walking, without memoising, into everything   *)
(* it calls; through a parameter it does not look, which keeps that walk   *)
(* out of the generated code. Without this, startup time grows             *)
(* exponentially with the size of the compiled program.                    *)
Via1(Op(_), g1)                             == Op(g1)
Via2(Op(_, _), g1, g2)                      == Op(g1, g2)
Via4(Op(_, _, _, _), g1, g2, g3, g4)        == Op(g1, g2, g3, g4)
Via5(Op(_, _, _, _, _), g1, g2, g3, g4, g5) == Op(g1, g2, g3, g4, g5)
Via6(Op(_, _, _, _, _, _), g1, g2, g3, g4, g5, g6) == Op(g1, g2, g3, g4, g5, g6)

NoProc  == "noproc"
NoWait  == [w |-> FALSE]
NoEnv   == <<>>
IdleFrame == [pc |-> "idle", env |-> NoEnv, wait |-> NoWait, ctx |-> [k |-> "none"]]
DoneFrame == [pc |-> "done", env |-> NoEnv, wait |-> NoWait, ctx |-> [k |-> "none"]]
DeadFrame == [pc |-> "exited", env |-> NoEnv, wait |-> NoWait, ctx |-> [k |-> "none"]]
\* about to run handle_continue(arg, state) / terminate(reason, state)
ContFrame(arg) == [pc |-> "cont", env |-> [arg |-> arg], wait |-> NoWait, ctx |-> [k |-> "none"]]
TermFrame(reason) ==
  [pc |-> "term", env |-> [reason |-> reason], wait |-> NoWait, ctx |-> [k |-> "none"]]
\* ... with the reply of {stop, Reason, Reply, State}, which gen_server
\* sends after terminate/2 has run (also when that raises)
\* ... of a gen_statem: terminate/3 gets the reason as it was raised (arg),
\* the process ends with reason (which has the stack trace of an error)
TermFrameA(reason, arg) ==
  [pc |-> "term", env |-> [reason |-> reason, arg |-> arg], wait |-> NoWait, ctx |-> [k |-> "none"]]
TermFrameR(reason, from, ref, val) ==
  [pc |-> "term", env |-> [reason |-> reason, rep |-> [to |-> from, ref |-> ref, val |-> val]],
   wait |-> NoWait, ctx |-> [k |-> "none"]]
\* the callbacks of a GenServer after init
ServerKinds == {"call", "oddcall", "cast", "info", "cont"}
\* posted: where the event the first callback postponed is, in the queue, or
\* (negative) among the postponed events. gla_acts: the timeout actions of
\* the callbacks before, which wait for the enter call (SmResult)
EnterFrame(old, gla_prior, posted, gla_acts) ==
  [pc |-> "smenter", wait |-> NoWait, ctx |-> [k |-> "none"],
   env |-> IF gla_acts = <<>> THEN [old |-> old, prior |-> gla_prior, posted |-> posted]
           ELSE [old |-> old, prior |-> gla_prior, posted |-> posted, gla_acts |-> gla_acts]]
GlaEnterCtx(ev, env) ==
  IF "gla_acts" \in DOMAIN env
  THEN [k |-> "statem", ev |-> ev, internal |-> FALSE, enter |-> TRUE, prior |-> env.prior, posted |-> env.posted, gla_acts |-> env.gla_acts]
  ELSE [k |-> "statem", ev |-> ev, internal |-> FALSE, enter |-> TRUE, prior |-> env.prior, posted |-> env.posted]

Alive(p) == status[p].alive
(* Processes started during the run. The scenario has spare processes      *)
(* (Spares, a sequence) that are not there yet: "unborn". spawn takes the  *)
(* first one that is left; a process that has ended is never used again,   *)
(* so a pid names one process for the whole run.                           *)
SpareSet  == {Spares[i] : i \in 1..Len(Spares)}
\* (lc: written by the kernel alone, so a process that ends with the reason
\* '$unborn' or '$nodedown' of its own is not taken for one of these)
Unborn(p) == ~status[p].alive /\ "lc" \in DOMAIN status[p] /\ status[p].reason = TAtom("$unborn")
\* A GenServer started during the run: its module (sys.dyn), else NoneT.
DynMod(p)   == IF p \in SpareSet THEN sys.dyn[p] ELSE NoneT
IsServer(p) == p \in Servers \/ DynMod(p) \in StartMods
\* ... and a gen_statem started during the run
IsStatem(p) == p \in Statems \/ DynMod(p) \in StartSmMods
\* ... with state enter calls (callback_mode has state_enter)
SmEnters(p) == p \in EnterStatems \/ DynMod(p) \in EnterSmMods
HasTerm(p)  == p \in HasTerminate \/ DynMod(p) \in TermMods
FreeSpares  == {i \in 1..Len(Spares) : Unborn(Spares[i])}
FirstSpare  == Spares[CHOOSE i \in FreeSpares : \A j \in FreeSpares : i <= j]
\* Names given during the run (sys.reg: pairs <<name, process>>, one per
\* name) come before the scenario's own; a name is free again when its
\* process is dead.
NodeAt(p) == IF GlaNodes = {} THEN TAtom("nonode@nohost") ELSE sys.place[p]
Remote(p, q) == GlaNodes # {} /\ q \in Procs /\ NodeAt(p) # NodeAt(q)
\* async_signals: :all (step 200): an ordinary message to another process
\* of the same node is on its way too, an entry of sys.doomed (kind "mail")
\* like one to another node, and arrives in a step of its own (Reap). The
\* config of such a check puts GlaMailTravelsOn in the place of this one.
GlaMailTravels == FALSE
GlaMailTravelsOn == TRUE
\* Laws.resources_released/2: the message of a timer has the timer's reference
\* beside it (`gla_tm`) while it is in the mailbox, which no code reads, for
\* two equal messages are not the same one (GlaOperations.inc). The config of
\* such a check puts GlaMarksTimersOn in the place of this one.
GlaMarksTimers == FALSE
GlaMarksTimersOn == TRUE
\* what p sends to q of its own node is on its way
GlaLater(p, q) == GlaMailTravels /\ q \in Procs /\ q # p /\ ~Remote(p, q)
\* ... or q is of another node
GlaAway(p, q) == Remote(p, q) \/ GlaLater(p, q)
RemoteAddress(p, t) ==
  IF IsPid(t) THEN Remote(p, PidOf(t))
  ELSE IF IsRef(t) THEN Remote(p, RefOf(t)[1])
  ELSE IsTup(t, 2) /\ IsAtom(Elem(t, 1)) /\ Elem(t, 2) \in GlaNodes /\ Elem(t, 2) # NodeAt(p)
\* Connections. sys.conn is the set of links that are there, a link being
\* the set of its two nodes; sys.connecting has the links that are being
\* set up (a send, a monitor or a link over a link that is not there sets
\* it up, unless the scenario has auto_connect: false, which is
\* -kernel dist_auto_connect never). Three nodes default to -connect_all false.
\* With connect_all, GnPartition and GnExchange change links too.
\* For two nodes there is nothing to tell apart.
AllLinks == TLCEval({e \in SUBSET GlaNodes : Cardinality(e) = 2})
Linked(s, a, b) == a = b \/ {a, b} \in s.conn
FullyLinked(s) == s.conn = AllLinks
ManyNodes == Cardinality(GlaNodes) > 2
\* {Name, Node} with a node that is none of the scenario's: nothing connects
\* to it. ({global, Name} is a name of :global. A monitor of such an address
\* is badarg on a node that has no name, GlaNodes = {}.)
GlaUnnamed == IF GlaNodes = {} THEN {TAtom("nonode@nohost")} ELSE {}
GlaNowhere(t) == /\ IsTup(t, 2) /\ IsAtom(Elem(t, 1)) /\ IsAtom(Elem(t, 2)) /\ Elem(t, 1) # TAtom("global")
                 /\ Elem(t, 2) \notin GlaNodes \cup GlaUnnamed
\* the node an address is on
AddrNode(p, t) == IF IsPid(t) /\ PidOf(t) \in Procs THEN NodeAt(PidOf(t))
                  ELSE IF IsRef(t) /\ RefOf(t)[1] \in Procs THEN NodeAt(RefOf(t)[1])
                  ELSE IF IsTup(t, 2) /\ IsAtom(Elem(t, 1)) /\ Elem(t, 2) \in GlaNodes THEN Elem(t, 2)
                  ELSE NodeAt(p)
\* a use of the link between a and b that sets it up when it is not there
\* (no link is made to a node that is down, see NodeDown)
Dial(s, a, b) == IF GlaNodes = {} \/ a = b \/ {a, b} \in s.conn \/ ~GlaAutoConnect \/ a \in s.down \/ b \in s.down THEN s
                 ELSE [s EXCEPT !.connecting = @ \cup {{a, b}}]
\* no link, and none is made: what is sent is lost, a monitor and a link
\* end with noconnection
\* (or the node is down: nothing connects to it)
Apart(p, n) == GlaNodes # {} /\ (~GlaAutoConnect \/ n \in sys.down) /\ ~Linked(sys, NodeAt(p), n)
\* p and q are processes of the two nodes of the link e
Across(e, p, q) == p \in Procs /\ q \in Procs /\ NodeAt(p) # NodeAt(q) /\ {NodeAt(p), NodeAt(q)} = e
LocalName(t) == IF IsTup(t, 2) /\ IsAtom(Elem(t, 1)) /\ Elem(t, 2) \in GlaNodes \cup GlaUnnamed
                THEN Elem(t, 1) ELSE t
\* registry: :source -- Elixir's own Registry runs in the model, and what
\* the kernel has to know of a registry (for names by :via) it reads where
\* Registry keeps it: the table named like the registry has the row
\* {-1, {Kind, Partitions, KeyTable, {Partition, PidTable}, Listeners}}
\* once its one partition has started; the key table of a unique registry
\* has a row {Key, {Pid, Value}} for every key.
TabIds == UNION {DOMAIN heap[q].tabs : q \in Procs}
AllTabs == [t \in TabIds |-> heap[CHOOSE q \in Procs : t \in DOMAIN heap[q].tabs].tabs[t]]
SrcRow(o) == /\ IsTup(o, 2) /\ Elem(o, 1) = TInt(-1) /\ IsTup(Elem(o, 2), 5)
             /\ IsTup(Elem(Elem(o, 2), 4), 2) /\ Elem(Elem(o, 2), 3) \in TabIds
SrcRegs == {t \in TabIds : IsAtom(t) /\ \E i \in 1..Len(AllTabs[t].objs) : SrcRow(AllTabs[t].objs[i])}
SrcInfo(t) == Elem(AllTabs[t].objs[CHOOSE i \in 1..Len(AllTabs[t].objs) : SrcRow(AllTabs[t].objs[i])], 2)
SrcRgk == {[name |-> t, kind |-> Elem(SrcInfo(t), 1), owner |-> PidOf(Elem(Elem(SrcInfo(t), 4), 1)),
            keys |-> Elem(SrcInfo(t), 3), pids |-> Elem(Elem(SrcInfo(t), 4), 2)] : t \in SrcRegs}
SrcRg == UNION {{[reg |-> k.name, key |-> Elem(AllTabs[k.keys].objs[i], 1),
                  pid |-> PidOf(Elem(Elem(AllTabs[k.keys].objs[i], 2), 1))] :
                   i \in {j \in 1..Len(AllTabs[k.keys].objs) :
                            LET o == AllTabs[k.keys].objs[j]
                            IN  IsTup(o, 2) /\ IsTup(Elem(o, 2), 2) /\ IsPid(Elem(Elem(o, 2), 1))}} :
                k \in {x \in SrcRgk : x.kind = TAtom("unique")}}
RgView  == IF GlaRegistrySource THEN SrcRg ELSE sys.rg
RgkView == IF GlaRegistrySource THEN SrcRgk ELSE sys.rgk

ResAt(p, t0) ==
  LET t == LocalName(t0)
      site == IF IsTup(t0, 2) THEN Elem(t0, 2) ELSE NodeAt(p)
      live == {e \in sys.reg : e[1] = t /\ status[e[2]].alive /\ NodeAt(e[2]) = site}
      q == Resolve(t)
  IN IF ViaReg(t) THEN ViaIn(t, RgView, {x \in Procs : Alive(x) /\ NodeAt(x) = site})
     ELSE IF live # {} THEN (CHOOSE e \in live : TRUE)[2]
     ELSE IF IsPid(t) \/ q = NoProc \/ NodeAt(q) = site THEN q ELSE NoProc
GlobalName(t) == IsTup(t, 2) /\ Elem(t, 1) = TAtom("global")
\* a set of terms as a sequence, in the order of the terms (nodes, names,
\* pids): what is listed does not depend on which element TLC's CHOOSE
\* takes from a set
RECURSIVE NodeSeq(_)
NodeSeq(S) == IF S = {} THEN <<>>
              ELSE LET x == CHOOSE e \in S : \A f \in S : ~TermLess(f, e) IN <<x>> \o NodeSeq(S \ {x})
GnLocal(p) == {e \in sys.gn : e.site = NodeAt(p)}
GnOwner(p, name) ==
  LET rows == {e \in GnLocal(p) : e.name = name /\ (Remote(p, e.pid) \/ Alive(e.pid))}
  IN IF rows = {} THEN NoProc ELSE (CHOOSE e \in rows : TRUE).pid
ServerAt(p, t) == IF GlobalName(t) THEN GnOwner(p, Elem(t, 2)) ELSE ResAt(p, t)
GnShared == ~ManyNodes \/ GlaConnectAll
\* a node has been down: the model has no :global for that
NodeLost(s) == s.down # {} \/ \E gla_n \in GlaNodes : s.boots[gla_n] > 0
\* What a name server has of each other node (global.erl): sys.gnKnown has
\* <<n, m>> while m is in the `known` of n; sys.gnDowns while n has the
\* nodedown of m in its mailbox; sys.gnFresh while n has had the nodeup of
\* the connection there is and no names exchanged over it; sys.gnRemoving
\* while n has asked for m's removal and not yet handled its nodedown.
GnKnownOf(s, n) == {m \in GlaNodes : <<n, m>> \in s.gnKnown}
GnGroup(n) == {n} \cup GnKnownOf(sys, n)
GnUp(n, m) == {n, m} \in sys.conn
GnUpGroup(n) == {n} \cup {m \in GnKnownOf(sys, n) : GnUp(n, m)}
\* A registrar that found a node of its list unreachable keeps the list
\* it got from get_known (set_lock_known): sys.gnReach. It takes the lock
\* of the largest node of the list first (the boss). When that is its own
\* node it has that lock before it connects to any other, and keeps it
\* (`first`) unless another node refuses: no exchange of names with its
\* node can start before the registration. Another node can refuse only
\* when somebody else has its lock, and GnReleased then takes `first`
\* back, whether that one came first or not.
GnReachOf(p) == {r \in sys.gnReach : r.by = p}
GnSites(p) == IF GnReachOf(p) # {} THEN (CHOOSE r \in GnReachOf(p) : TRUE).sites ELSE GnGroup(NodeAt(p))
GnBoss(sites) == CHOOSE n \in sites : \A m \in sites : ~TermLess(n, m)
GnReleased(reach, sites) == {IF r.sites \cap sites # {} THEN [r EXCEPT !.first = FALSE] ELSE r : r \in reach}
GnChanging == sys.gnLost # {} \/ sys.gnCuts # {} \/ sys.gnDowns # {}
\* "is_node_potentially_known": known, or a connection whose init_connect
\* has arrived ({pending, Node}); whether it has is not followed, so a
\* connection with no names exchanged yet counts both ways.
GnFreshAt(n, m) == <<n, m>> \in sys.gnFresh /\ GnUp(n, m) /\ <<n, m>> \notin sys.gnDowns
\* (so is one whose nodedown waits behind the last message of an exchange,
\* see sys.gnLate below)
GnOwnLate(s, n, m) == {gla_l \in s.gnLate : gla_l.kind = "gn_own" /\ gla_l.gn_at = n /\ gla_l.from = m}
GnMaybe(n, m) == IF <<n, m>> \in sys.gnKnown \/ GnOwnLate(sys, n, m) # {} THEN {TRUE}
                 ELSE IF GnFreshAt(n, m) THEN {TRUE, FALSE} ELSE {FALSE}
GnPairs(e) == {<<n, m>> \in e \X e : n # m}
\* A remove_connection on its way is <<from, to, {}>>. What the processes of
\* its sender's node had sent to the receiver's node is ahead of it in the
\* connection and arrives before it. What they send later is behind it,
\* at the positions from GlaGap on (GapPos), and is lost when the
\* receiver disconnects.
GlaGap == 1000
GapPos(s, p, q, pos) ==
  IF s.gnCuts = {} \/ pos >= GlaGap \/ p \notin Procs \/ q \notin Procs THEN pos
  ELSE IF <<s.place[p], s.place[q], {}>> \in s.gnCuts THEN GlaGap ELSE pos
\* The request is dealt with: the signals from the node n to the node m
\* that came after it move up behind those before it.
Evened(D, n, m) ==
  LET line(p, q) == {d[5] : d \in {d \in D : d[3] = p /\ d[1] = q /\ d[5] < GlaGap}}
      size(p, q) == IF line(p, q) = {} THEN 0 ELSE 1 + (CHOOSE k \in line(p, q) : \A l \in line(p, q) : k >= l)
      moved(p, q, k) == IF k < GlaGap - 1 THEN k ELSE k - GlaGap + size(p, q)
      over(d) == d[3] \in Procs /\ d[1] \in Procs /\ NodeAt(d[3]) = n /\ NodeAt(d[1]) = m
  IN IF \A d \in D : d[5] < GlaGap THEN D
     ELSE {IF ~over(d) THEN d
           ELSE LET e == [d EXCEPT ![5] = moved(d[3], d[1], @)]
                IN IF Len(d) = 7 THEN [e EXCEPT ![7] = {<<a[1], moved(d[3], a[1], a[2])>> : a \in @}] ELSE e : d \in D}
\* a nodedown that is not reported to the other nodes
GnQuietDown(d) == d \in sys.gnRemoving \/ ~(GlaConnectAll /\ ManyNodes)
\* The order of the two ends of a link never changes. Without TLCEval
\* TLC can leave the functions lazy and repeat TermLess on every lookup.
GnLower == TLCEval([e \in AllLinks |-> CHOOSE n \in e : \A m \in e : ~TermLess(m, n)])
GnHigher == TLCEval([e \in AllLinks |-> CHOOSE n \in e : n # GnLower[e]])
GnLo(e) == GnLower[e]
GnHi(e) == GnHigher[e]
\* The exchange of names over a new connection (the lockers, the
\* resolvers, resolved and new_nodes): the two nodes, the nodes each has
\* locked (ga of the smaller, gb of the other), the conflicts decided,
\* and then the operations every node of both sides is to apply and the
\* nodes that have not yet done so.
\* A node that one of the two still listed with the connection gone gets
\* its new_nodes over a new connection, when the lock of the exchange is
\* gone there: sys.gnLate, kind "gn_new". Nothing waits for that,
\* another exchange neither (but one over that connection, whose messages
\* are behind it).
\* What is in the mailbox of a name server when a connection goes is
\* still handled, before the nodedown (docs/STEP41.md, step 183). The
\* other kinds of sys.gnLate are messages that may be there:
\*   "gn_own"   an end of the exchange has the other end's `resolved`: it
\*              takes the names and nodes and tells the nodes it lists.
\*              The session of the message is over at the nodedown;
\*   "gn_told"  new_nodes from such an end, over a connection that is there;
\*   "gn_cut"   new_nodes from a node whose connection has gone since.
\* [kind, gn_at, from, ops, gn_add, gn_locks]: the operations and nodes, and the
\* nodes the locker of the end holds global's lock on until then. (The
\* other end's locker asks the server `gn_at` to delete its lock too. Real
\* nodes wait for the answer, or do not when the connection for that is
\* not made: it is not waited for here.)
\* (Fields, texts and names that are new here begin with gn_ or gla_: TLC
\* orders strings by where it reads them first, and an atom of the program
\* that is written here would change place in its traces.)
GnLateLocks(sites) == \/ \E gla_l \in sys.gnLate : gla_l.gn_locks \cap sites # {}
                      \/ \E gla_h \in sys.gn_held : gla_h.gn_sites \cap sites # {}
                      \/ \E gla_b \in sys.gn_busy : gla_b[3] \in sites /\ gla_b[3] # gla_b[2]
\* A node that takes other nodes from an exchange tells each of them that
\* it is in sync with it (sync_others: a process of its own sends in_sync,
\* and connects for that). The other name server ends its session with the
\* sender, if it has one, and tells it nothing: the sender either listed it
\* already, or is about to be told. After a cut neither has to be so. Then
\* the sender can have a session too, over the new connection. When the
\* answer to the sender's first message (init_connect_ack) was handled
\* before the in_sync, the sender's locker takes the lock of the nodes it
\* lists, of its own and of the other one, asks the other locker for its
\* part and waits: the other name server drops the question (lock_set with
\* an old tag). lock_is_set/5 has no time limit.
\*   gn_in    <<from, to>>: an in_sync that is not handled yet, where the
\*            receiver may not have been told of the sender otherwise;
\*   gn_quit  <<n, m>>: n has ended its session with m for such a message.
\*            For sync/0 the two are in sync;
\*   gn_held  [gn_by, gn_him, gn_sites]: the locker of the first waits for the
\*            second and has the lock on these nodes, until their connection
\*            goes or its own server gives up the second.
GnHalfOpen(d) == /\ <<d[2], d[1]>> \in sys.gn_quit /\ d \in sys.gnFresh /\ d \notin sys.gnKnown
                 /\ GnUp(d[1], d[2]) /\ d \notin sys.gnDowns
                 /\ ~\E gla_h \in sys.gn_held : gla_h.gn_by = d[1]
GnExOff == [on |-> FALSE, edge |-> {}, phase |-> "", dec |-> {}, ops |-> {}, todo |-> {},
            ga |-> {}, gb |-> {}, adda |-> {}, addb |-> {}]
GnExTidy(ex) == IF ex.phase # "apply" \/ ex.todo # {} THEN ex ELSE GnExOff
\* (when all have applied the operations nothing reads them, the lists of
\* nodes and the decisions any more)
GnExDone(ex) == IF ex.todo # {} THEN ex
                ELSE [ex EXCEPT !.phase = "unlock", !.dec = {}, !.ops = {}, !.adda = {}, !.addb = {}]
\* The lockers of the two nodes have global's lock on their own nodes, on
\* those these list and on each other until everything is applied (phase
\* "unlock"). They then ask each of these nodes to delete it (del_lock,
\* a gen_server:multi_call, which connects): a connection of a locker that
\* goes before that is made again, whoever closed it. So is one of a
\* registrar (GnDeliver).
GnExLocks(ex, lk) ==
  /\ ex.on
  /\ \/ lk = ex.edge
     \/ GnLo(ex.edge) \in lk /\ lk \subseteq ex.ga \cup {GnLo(ex.edge)}
     \/ GnHi(ex.edge) \in lk /\ lk \subseteq ex.gb \cup {GnHi(ex.edge)}
\* An end of the exchange gives up before it has applied the operations:
\* it and the nodes it would have told keep what they had.
GnExDropSide(ex, e) ==
  IF ~ex.on \/ e \notin ex.todo THEN ex
  ELSE LET lo == e = GnLo(ex.edge)
           todo == ex.todo \ ((IF lo THEN ex.ga ELSE ex.gb) \ (IF lo THEN ex.gb ELSE ex.ga))
       IN GnExTidy(IF lo THEN [ex EXCEPT !.ga = {}, !.todo = todo] ELSE [ex EXCEPT !.gb = {}, !.todo = todo])
\* The link lk goes during an exchange.
GnExCut(ex, lk) ==
  IF ~ex.on THEN ex
  ELSE IF lk = ex.edge
  THEN (IF ex.phase = "resolve" THEN GnExOff ELSE GnExDropSide(GnExDropSide(ex, GnLo(ex.edge)), GnHi(ex.edge)))
  ELSE IF lk \cap ex.edge = {} THEN ex
  ELSE LET e == CHOOSE n \in lk \cap ex.edge : TRUE
           x == CHOOSE n \in lk : n # e
           lo == e = GnLo(ex.edge)
           todo == IF x \in (IF lo THEN ex.gb ELSE ex.ga) THEN ex.todo ELSE ex.todo \ {x}
           nx == IF lo THEN [ex EXCEPT !.ga = @ \ {x}, !.todo = todo]
                 ELSE [ex EXCEPT !.gb = @ \ {x}, !.todo = todo]
       IN GnExTidy(nx)
\* The default resolver runs on the node of the process that the smaller
\* node of the exchange has under the name: that node calls it there
\* (exchange_names, rpc:call) and waits for the answer before it tells any
\* node what to apply (docs/STEP41.md, step 188). The kill ("gnexit") is
\* sent from there. Where that is the node of the process it kills, the
\* signal in sys.doomed is the call: it is lost with the connection of the
\* smaller node to that one, and with no other. (Its sender is then a
\* process of the smaller node or, if the other process is not there, the
\* loser itself.)
\* GnCalled: the kill gla_d is such a call, and has not come back.
GnCalled(ex, gla_d) ==
  /\ gla_d[4] = "gnexit" /\ ex.on
  /\ \E gla_c \in ex.dec : gla_c.pid # gla_d[1] /\
       \E gla_e \in sys.gn : gla_e.site = GnLo(ex.edge) /\ gla_e.name = gla_c.name /\ gla_e.pid = gla_d[1]
\* the kill is on its way over the link lk
GnKillOver(gla_d, lk) ==
  /\ gla_d[4] = "gnexit"
  /\ IF Remote(gla_d[3], gla_d[1]) THEN Across(lk, gla_d[3], gla_d[1])
     ELSE GnCalled(sys.gnEx, gla_d) /\ lk = {GnLo(sys.gnEx.edge), NodeAt(gla_d[1])}
\* What is in sys.gnLate when the link lk has gone. An end that had not
\* applied the operations can have the message with them, if the kill of
\* the resolver, which is ahead of it, has arrived. So can a third node
\* that an end which has applied them tells. The node that closes the
\* connection itself has ended the session before, and resolved belongs
\* to it; new_nodes does not, and comes from the other node's locker, not
\* from the server that asked for the disconnect: it is applied. (Nothing
\* to apply where no operation and no node is new to an end. Without a
\* name the message only lists nodes. That connects them, and what
\* follows for sync/0 and registrations is in GnInSync. Where the code
\* cannot use :global, GlaGlobal, both are left out: the number of states
\* grows too much. The result says so among its assumptions.)
GnLateCut(ex, lk, gla_closer) ==
  LET gla_other(n) == CHOOSE m \in lk : m # n
      gla_side(e) == IF e = GnLo(ex.edge) THEN ex.ga ELSE ex.gb
      gla_add(e) == (IF e = GnLo(ex.edge) THEN ex.adda ELSE ex.addb) \ {e}
      gla_killed(n) == \E d \in sys.doomed : NodeAt(d[1]) = n /\ GnKillOver(d, lk)
      \* (the smaller end still waits for its resolver's answer: the other
      \* one has no `resolved`; the smaller one hears that the call failed
      \* after its nodedown, 90 of 90 runs on real nodes)
      gla_calls(n) == \E d \in sys.doomed : GnCalled(ex, d) /\ NodeAt(d[1]) # GnLo(ex.edge)
                                            /\ (n = GnLo(ex.edge) => GnKillOver(d, lk))
      gla_named == ex.ops # {} \/ (GlaGlobal /\ (ex.ga \cup ex.gb \cup ex.adda \cup ex.addb) # ex.edge)
      gla_own == {[kind |-> "gn_own", gn_at |-> n, from |-> gla_other(n), ops |-> ex.ops, gn_add |-> gla_add(n),
                   gn_locks |-> gla_side(n) \cup {n}] :
                    n \in {n \in lk \cap ex.todo : ~gla_killed(n) /\ ~gla_calls(n) /\ gla_named}}
      gla_news == {[kind |-> "gn_cut", gn_at |-> gla_other(e), from |-> e, ops |-> ex.ops,
                    gn_add |-> gla_add(e) \ {gla_other(e)}, gn_locks |-> {gla_other(e)}] :
                     e \in {e \in lk \cap ex.edge : gla_named /\ e \notin ex.todo /\ gla_other(e) \in ex.todo \cap gla_side(e)
                                                    /\ ~gla_killed(gla_other(e))}}
      gla_there == {IF {gla_l.gn_at, gla_l.from} # lk \/ gla_l.kind = "gn_own" THEN gla_l
                    ELSE [gla_l EXCEPT !.kind = "gn_cut"] : gla_l \in sys.gnLate}
  IN {gla_l \in gla_there \cup (IF ~ex.on \/ ex.phase # "apply" THEN {} ELSE IF lk = ex.edge THEN gla_own ELSE gla_news) :
        {gla_l.gn_at, gla_l.from} # lk \/ gla_l.gn_at # gla_closer \/ gla_l.kind = "gn_cut"}
\* The nodes that an end, or a node told by it, takes from the exchange.
GnAdds(ex, x) == ((IF x \in ex.ga THEN ex.adda ELSE {}) \cup (IF x \in ex.gb THEN ex.addb ELSE {}))
                   \ (IF x \in ex.edge THEN ex.edge ELSE {x})
\* A cut takes nodes out of an exchange: who has applied it has told them
\* in_sync, and nobody tells them of the exchange (gla_to: what is left).
GnUntold(ex, gla_to) ==
  IF ~GlaGlobal \/ ~ex.on \/ ex.phase # "apply" THEN {}
  ELSE {d \in (ex.ga \cup ex.gb) \X (ex.todo \ gla_to.todo) :
          d[1] \notin ex.todo /\ d[2] \in GnAdds(ex, d[1]) /\ d \in sys.gnKnown}
\* The locker of an end that had the last message of an exchange deletes
\* its lock on the nodes it has told, which connects to them (as GnExLocks).
GnLateDials(lk) ==
  \E gla_l \in sys.gnLate : gla_l.kind = "gn_told" /\ gla_l.gn_at \in lk
                            /\ lk \subseteq gla_l.gn_locks \cup {gla_l.from}
\* A cut takes the connection of an exchange, and an end may have the last
\* message of it (docs/STEP41.md, step 187). Both lockers have their locks
\* then and do nothing until their own name server tells them that the
\* exchange is over: when it applies that message, or handles the
\* nodedown. Only then a locker deletes its lock, and connects for that if
\* it had asked the other node for its lock as well. At least one of the
\* two had; which one is a matter of time.
\*   gn_dial  <<n, m>>: the server of n has not told its locker yet that the
\*            exchange with m is over. While both have not, nothing of
\*            :global connects them. (The step that begins an exchange has
\*            both locks. A real locker that is still asking for them can
\*            connect at once; then nobody has the last message:
\*            GnLockerConnects.) When one has, its locker may be the one
\*            that connects. When both have, one has done so. (<<n, m,
\*            "gn_only">>: the locker of m has exchanged names with another
\*            node since. So it was not the one that connects: GnNotIts);
\*   gn_busy  <<n, m, x>>: the locker of n has connected, and m still has the
\*            nodedown in front of its request. Until m has handled that the
\*            locker of n takes part in no other exchange, and the lock on
\*            x, the largest of its nodes, which it asks last, is kept.
\* Three more things are in gn_dial (step 188):
\*   <<n, m, "gn_set">>   beside <<n, m>> and <<m, n>>: a resolver had decided
\*            before the cut. So both lockers had their locks, and neither
\*            connects before its server has told it;
\*   <<n, m, "gn_again">>  the two were connected again and that connection
\*            went too, and n still has the last message of the exchange.
\*            Its server connects when it goes on (it has the nodeup of the
\*            second connection behind that message, and greets m);
\*   <<n, x, "gn_third">>  n is an end of an exchange that has come further
\*            than its locks, and the cut took its connection to a third
\*            node x that it has locked. Its locker connects to x when
\*            its server has told it, and not before (GnThirdConnects).
GnIsThird(d) == Len(d) = 3 /\ d[3] = "gn_third"
GnDialsOf(s, e) == {d \in s.gn_dial : {d[1], d[2]} = e /\ ~GnIsThird(d)}
GnToldOff(s, n, m) ==
  IF ~\E d \in GnDialsOf(s, {n, m}) : d[1] = n THEN s
  ELSE [s EXCEPT !.gn_dial = {d \in @ : d[1] # n \/ d[2] # m \/ GnIsThird(d)},
                 !.connecting = IF <<m, n>> \in s.gn_dial \/ {n, m} \in s.conn THEN @ ELSE @ \cup {{n, m}}]
GnNotIts(dials, e) == {IF Len(d) = 2 /\ d[2] \in e THEN <<d[1], d[2], "gn_only">> ELSE d : d \in dials}
\* an end of an exchange that has not applied it
GnUndone(ex, n) == ex.on /\ n \in ex.edge /\ (ex.phase = "resolve" \/ n \in ex.todo)
\* a conflict was decided and neither end has applied the names
GnDecided(ex, lk) == ex.on /\ ex.edge = lk /\ (ex.dec # {} \/ sys.gnResolver.worker # NoProc) /\ \A n \in ex.edge : GnUndone(ex, n)
\* the server of n has still to tell its locker that an exchange is over
GnHeldUp(s, n) == GnUndone(s.gnEx, n) \/ \E gla_l \in s.gnLate : gla_l.kind = "gn_own" /\ gla_l.gn_at = n
\* (gla_told, gla_downs: sys.gnLate and sys.gnDowns after the cut)
GnCutDials(ex, lk, gla_closer, gla_told, gla_downs) ==
  IF GnDialsOf(sys, lk) # {} THEN GnDialsOf(sys, lk)
  ELSE IF GnDecided(ex, lk)
  THEN LET gla_ds == {d \in GnPairs(lk) : d[1] # gla_closer /\ d \in gla_downs}
       IN gla_ds \cup (IF gla_ds = GnPairs(lk) THEN {<<GnLo(lk), GnHi(lk), "gn_set">>} ELSE {})
  ELSE IF ~\E gla_l \in gla_told : gla_l.kind = "gn_own" /\ {gla_l.gn_at, gla_l.from} = lk THEN {}
  ELSE IF ~ex.on \/ ex.edge # lk
  THEN {<<d[1], d[2], "gn_again">> : d \in {d \in GnPairs(lk) \cap gla_downs : \E gla_l \in gla_told :
                                                gla_l.kind = "gn_own" /\ gla_l.gn_at = d[1] /\ gla_l.from = d[2]}}
  ELSE {d \in GnPairs(lk) : d[1] \in ex.todo /\ d[1] # gla_closer /\ d \in gla_downs}
\* The cut takes the connection of an end to a third node. (While nobody
\* has decided or applied anything the run may be one in which the locker
\* was still asking for its locks. Then it connects at once.)
GnThirdDials(ex, lk) ==
  {<<d[1], d[2], "gn_third">> : d \in {d \in GnPairs(lk) :
     \/ /\ GnUndone(ex, d[1]) /\ d[2] \notin ex.edge /\ GnExLocks(ex, lk)
        /\ (ex.dec # {} \/ sys.gnResolver.worker # NoProc \/ \E n \in ex.edge : ~GnUndone(ex, n))
     \/ \E gla_l \in sys.gnLate : gla_l.kind = "gn_own" /\ gla_l.gn_at = d[1] /\ gla_l.from # d[2] /\ d[2] \in gla_l.gn_locks}}
GnWithout(rows, sites, name) == {e \in rows : e.site \notin sites \/ e.name # name}
GnUpdate(rows, sites, name, q, method) ==
  GnWithout(rows, sites, name) \cup
    (IF q = NoProc THEN {} ELSE
      {[site |-> site, name |-> name, pid |-> q, method |-> method, gone |-> FALSE] : site \in sites})

GnWrite(s, p, name, q, method) == [s EXCEPT !.gn = GnUpdate(@, GnSites(p), name, q, method)]
GnDefault == TTup(<<TAtom("global"), TAtom("random_exit_name")>>)
Res(t) == ResAt(CHOOSE p \in Procs : TRUE, t)
NameTaken(p, n) == ResAt(p, n) # NoProc /\ Alive(ResAt(p, n))
Named(s, n, q, p) == [s EXCEPT !.reg = {e \in @ : e[1] # n \/ NodeAt(e[2]) # NodeAt(p)} \cup {<<n, q>>}]
\* A process that waits for the GenServer it started to finish init/1.
Starting(p) == frame[p].wait.w /\ "start" \in DOMAIN frame[p].wait
SpawnFrame(f) == [pc |-> "gla_spawned", env |-> [f |-> f], wait |-> [w |-> FALSE],
                  ctx |-> [k |-> "script"]]
IsTagged(v, n, tag) == IsTup(v, n) /\ Elem(v, 1) = TAtom(tag)

-----------------------------------------------------------------------------
(* Selective receive: first message, oldest first, that satisfies Pred.    *)
FirstMatchIdx(q, Pred(_)) ==
  IF Len(q) = 0 THEN 0
  ELSE IF Pred(q[1]) THEN 1
  ELSE LET m == {i \in 2..Len(q) : Pred(q[i])}
       IN  IF m = {} THEN 0 ELSE CHOOSE i \in m : \A j \in m : i <= j
RemoveAt(q, i) == SubSeq(q, 1, i - 1) \o SubSeq(q, i + 1, Len(q))

(* A process waits either for the reply to a call ([w, ref, to]) or in a  *)
(* receive ([w, after]).                                                   *)
Calling(p)   == frame[p].wait.w /\ "ref" \in DOMAIN frame[p].wait
\* A reply goes to the alias of the call (OTP 24 and later): the answer to
\* a call that timed out is dropped. (sys.late: the references of such
\* calls. A reference a process made itself is not an alias.)
AliasTag(t) == IsImp(t) /\ t.il = <<TAtom("alias")>> /\ IsRef(t.it)
\* multi_call uses [[alias | Alias] | Monitor] for each server.
MultiTag(t) == IsImp(t) /\ Len(t.il) = 1 /\ AliasTag(t.il[1]) /\ IsRef(t.it)
ReplyAlias(t) == IF MultiTag(t) THEN RefOf(t.il[1].it) ELSE RefOf(t.it)
UserAlias(ref) == Len(ref) = 1 /\ (AliasTag(ref[1]) \/ MultiTag(ref[1]))
ReplyDest(q, ref) == IF UserAlias(ref) THEN ReplyAlias(ref[1])[1] ELSE q
\* (sys.atag: a request of send_request is an alias while its monitor is
\* there, a call while it waits)
ReplyLive(q, ref) == Alive(q) /\ ref \notin sys.late
                     /\ (ref \in sys.atag => (\E a \in sys.als : a.ref = ref) \/ (Calling(q) /\ frame[q].wait.ref = ref))
                     /\ (~UserAlias(ref) \/ \E a \in sys.als : a.ref = ReplyAlias(ref[1]))
Receiving(p) == frame[p].wait.w /\ "after" \in DOMAIN frame[p].wait

IsReplyFor(m, ref) == m.k = "reply" /\ m.ref = ref
\* The tag of a request: its reference, or [alias | Reference] for one
\* made with gen:send_request (sys.atag has those references), which is
\* how the reply then reads: {[alias | Ref], Reply}.
IsTag(t)     == IsRef(t) \/ AliasTag(t) \/ MultiTag(t)
\* A bare reference taken from [alias | Ref] is a different tag. Store
\* it literally so TagTerm preserves it and it cannot satisfy that call.
TagRef(t)    == IF IsRef(t) THEN (IF RefOf(t) \in sys.atag THEN <<t>> ELSE RefOf(t))
                ELSE IF AliasTag(t) /\ RefOf(t.it) \in sys.atag THEN RefOf(t.it) ELSE <<t>>
TagTerm(ref) == IF Len(ref) = 1 THEN ref[1] ELSE IF ref \in sys.atag THEN TImp(<<TAtom("alias")>>, TRef(ref[1], ref[2]))
                ELSE TRef(ref[1], ref[2])
\* A reply is the message {Tag, Reply}, whoever sent it and how: also one
\* that is written out, send(Pid, {Tag, Reply}).
GlaHandReply(m, ref) == m.k = "info" /\ IsTup(m.msg, 2) /\ Elem(m.msg, 1) = TagTerm(ref)
GlaReplyVal(m) == IF m.k = "info" THEN Elem(m.msg, 2) ELSE m.val
ReplyIdx(p) == LET ref == frame[p].wait.ref
               IN  FirstMatchIdx(mbox[p], LAMBDA m : IsReplyFor(m, ref) \/ GlaHandReply(m, ref))
StartIdx(p) == LET ref == frame[p].wait.start
               IN  FirstMatchIdx(mbox[p], LAMBDA m : IsReplyFor(m, ref))

-----------------------------------------------------------------------------
(* Links, monitors, trap_exit, timers.                                     *)
(*                                                                         *)
(*   links   set of {p, q}, processes of one node                          *)
(*   flk     links made by signals, <<p, q>> for the half held by p        *)
(*           (see "Links between two nodes")                               *)
(*   mons    set of [ref, by, of, obj]: `by` monitors `of`; obj is what    *)
(*           the DOWN message names (the pid, or {name, node})             *)
(*   trap    processes with trap_exit set                                  *)
(*   timers  set of [ref, to, msg, time], pending                          *)
(*   fired   how many timers have fired                                    *)
(*   doomed  queued signals: recipient, payload, sender, kind, position   *)
(*                                                                         *)
(* Consistent with the delivery assumption (a message is in the receiver's *)
(* mailbox when it is sent), an exit signal takes effect when it is sent:  *)
(* nothing else runs between a death and the EXIT / DOWN messages and      *)
(* kills that follow from it (see Settled). Between two nodes it is a      *)
(* signal on its way, as a message is (FarNews).                           *)
(*   sm      per gen_statem: q, events to handle before the mailbox        *)
(*           (next_event actions, retried postponed events, zero           *)
(*           timeouts); post, the postponed events                         *)
(* A timer is [ref, to, msg, time, ev, nm]; ev and nm are NoneT except for *)
(* gen_statem timeouts, which arrive as events of type ev.                 *)
(*   fired   how many timers have fired, per budget: one for each kind of   *)
(*           timer the scenario gives a budget of its own (TimerKinds: the  *)
(*           place it is started, or "idle"), and "any" for all the others  *)
(*   ctmo    how many calls have timed out; late: their references          *)
SysInit == [place |-> [p \in (IF GlaNodes = {} THEN {} ELSE Procs) |-> GlaInitialNode(p)], conn |-> GlaInitialLinks, connecting |-> {}, nmon |-> {},
            down |-> {},    \* the nodes that are down (NodeDown)
            boots |-> [gla_n \in GlaNodes |-> 0],   \* how often a node has started again
            nodemon |-> {},  \* monitor_node(Node, true): <<process, node>>
            links |-> {}, flk |-> {}, mons |-> {}, trap |-> {}, timers |-> {},
            fired |-> [c \in TimerKinds \cup {"any"} |-> 0], ctmo |-> 0, late |-> {},
            now |-> 0,      \* the clock (it moves only with the scenario's clock option)
            doomed |-> {},
            dyn |-> [p \in SpareSet |-> NoneT],   \* modules of started GenServers
            reg |-> {},     \* names registered during the run
            als |-> {},     \* active aliases: [ref, mode]
            pt  |-> {},     \* persistent_term: pairs <<key, value>>
            rgk |-> {},     \* registries: [name, kind, owner]
            rgp |-> {},     \* Registry pid index, read by keys/2
            rg  |-> {},     \* their entries: [reg, key, pid, val, owner]
            \* how many unique integers a node has made since it started
            \* (erlang:unique_integer counts per VM: see "unique_int")
            uniq |-> [gla_n \in (IF GlaNodes = {} THEN {TAtom("nonode@nohost")} ELSE GlaNodes) |-> 0],
            rgm |-> {},     \* their metadata: [reg, key, val, owner]
            pgWatch |-> {}, \* subscriptions to a scope or one of its groups
            pgs |-> {},     \* pg scopes: <<scope, owner>>
            pg  |-> {},     \* local entries: <<scope pid, group, member, position>>
            pg_order |-> {}, \* what is known of the order of pids (PgOrders)
            pg_said |-> <<>>, \* <<scope, group, list>> of the last leave, where its list says more than who left
            gl  |-> {},     \* global locks: [site, res, req, pid]
            glCalls |-> {},  \* requests and replies of a lock multi_call
            gn |-> {},       \* global name server rows: site, name, pid and resolver
            gnKnown |-> IF GnShared THEN UNION {GnPairs(e) : e \in GlaInitialLinks} ELSE {},
            gnDowns |-> {}, gnFresh |-> {}, gnRemoving |-> {},
            gnLost |-> {}, gnCuts |-> {}, \* lost_connection and remove_connection
            gnEx |-> GnExOff, gnLate |-> {}, gnReach |-> {},
            gn_in |-> {}, gn_packed |-> FALSE, gn_quit |-> {}, gn_held |-> {}, \* in_sync, and what it leaves
            gn_ack |-> {}, gn_cancel |-> {}, \* answers of a session that is over
            gn_dial |-> {}, gn_busy |-> {}, \* lockers after a cut (GnToldOff)
            gnWrites |-> {}, gnResolver |-> [worker |-> NoProc], gn_abort |-> {},
            ldr |-> {},     \* group leaders that were set: <<process, leader>>
            atag |-> {},    \* references of requests made with send_request
            mtag |-> {},    \* monitors with a tag of their own: <<reference, tag>>
            rpcw |-> {},    \* the workers of :erpc calls, including abandoned calls
            cnt |-> {},     \* counters and atomics: [ref, v], v the values
            par |-> [p \in SpareSet |-> "noproc"],   \* who started a GenServer with start_link
            sm |-> [p \in Procs |-> [q |-> <<>>, post |-> <<>>]]]
Counter(t)  == IF t.kind \in TimerKinds THEN t.kind ELSE "any"
Budget(c)   == IF c = "any" THEN MaxTimerFires ELSE KindBudget(c)
Spent(t)    == sys.fired[Counter(t)] >= Budget(Counter(t))
\* a kind held at zero: the scenario assumes such a timer never fires
Held(t)     == Counter(t) # "any" /\ Budget(Counter(t)) = 0
\* the timeout a callback returned: {noreply, State, Timeout}
IdleRef(p)  == <<p, -9>>
\* With the clock (GlaClock) a timer fires when the time has come: t.at.
\* The time left of a timer, as cancel_timer reports it:
TimeLeft(t) == IF GlaClock THEN TInt(IF t.at > sys.now THEN t.at - sys.now ELSE 0) ELSE t.time
\* (idle: the time, or {timeout, Time, Message} of OTP 28, which sends
\* Message instead of timeout)
TimeOpts(x) == IF IsTup(x, 3) THEN <<>> ELSE IF IsList(Elem(x, 4)) THEN Elem(x, 4).l ELSE <<Elem(x, 4)>>
AbsTime(x) == LET opts == TimeOpts(x) IN opts # <<>> /\ Elem(opts[Len(opts)], 2) = True
IdleTimer(p, idle) ==
  LET time == IF IsInt(idle) THEN idle ELSE Elem(idle, 2)
      \* (that one is a timer of its own; the integer is the time of a receive)
      gla_as(t) == IF IsInt(idle) THEN t ELSE [x \in DOMAIN t \cup {"gla_timer"} |-> IF x = "gla_timer" THEN TRUE ELSE t[x]]
  IN gla_as(
  [ref |-> IdleRef(p), to |-> TPid(p),
   msg |-> IF IsInt(idle) THEN TAtom("timeout") ELSE Elem(idle, 3), at |-> IF ~IsInt(idle) /\ AbsTime(idle) THEN time.i ELSE sys.now + time.i,
   time |-> time, ev |-> NoneT, nm |-> NoneT, gone |-> FALSE, ack |-> NoProc, kind |-> "idle",
   done |-> FALSE, fly |-> FALSE])
\* After a request of sys the loop of a GenServer begins its receive again,
\* with the whole time.
GlaIdleAgain(s, p) ==
  IF ~GlaClock THEN s
  ELSE [s EXCEPT !.timers = {IF t.ref = IdleRef(p) /\ "gla_timer" \notin DOMAIN t
                             THEN [t EXCEPT !.at = s.now + t.time.i] ELSE t : t \in @}]

\* A timer for a pid goes with that process (ERTS cancels the timers of a
\* process first thing when it exits): one that is still listed for a
\* dead process is not there for read_timer and cancel_timer.
TimerHas(t) == ~(IsPid(t.to) /\ PidOf(t.to) \in Procs /\ ~status[PidOf(t.to)].alive)
Info(msg) == [k |-> "info", msg |-> msg]
GlaTimed(t) == IF GlaMarksTimers THEN [k |-> "info", msg |-> t.msg, gla_tm |-> t.ref] ELSE Info(t.msg)
ExitMsg(from, reason) == Info(TTup(<<TAtom("EXIT"), TPid(from), reason>>))
\* monitor(process, P, [{tag, Tag}]): the message has Tag where 'DOWN' is
\* (gen_server:multi_call and erpc:multicall monitor so, and what they
\* leave in the mailbox is no {'DOWN', ...} that a handle_info/2 or a
\* receive of the program would take for one).
MonTag(ref) == IF \E e \in sys.mtag : e[1] = ref
               THEN (CHOOSE e \in sys.mtag : e[1] = ref)[2] ELSE TAtom("DOWN")
DownMsgT(tag, ref, obj, reason) ==
  Info(TTup(<<tag, TRef(ref[1], ref[2]), TAtom("process"), obj, reason>>))
DownMsg(ref, obj, reason) == DownMsgT(MonTag(ref), ref, obj, reason)
TagOpt(o) == IsList(o) /\ Len(o.l) = 1 /\ IsTup(o.l[1], 2) /\ Elem(o.l[1], 1) = TAtom("tag")
\* A message sent through an alias is the receiver's when the receiver
\* has handled it as a signal, which it does when it gets to a receive.
\* Until then it is taken back if the alias ends first: on the BEAM
\* send(Alias, M), unalias(Alias) loses M even when a process sends to
\* itself. (al: the alias the message came through, while it is unseen.)
AliasSeen(q) == [i \in 1..Len(q) |-> IF "al" \in DOMAIN q[i] THEN [k |-> "info", msg |-> q[i].msg]
                                ELSE q[i]]
AliasOpt(mode) == TList(<<TTup(<<TAtom("alias"), TAtom(mode)>>)>>)
\* Who a message sent to a reference goes to: the process the reference is
\* an alias of, while it is one; else nobody (the message is dropped).
\* (The reference of a call with a finite timeout is one while the call
\* waits. It is not in sys.als: the call says it.)
GlaCallAlias(r) == r \in sys.atag /\ Calling(r[1]) /\ "far" \notin DOMAIN frame[r[1]].wait /\ frame[r[1]].wait.ref = r
AliasOf(r) == IF (\E a \in sys.als : a.ref = r) \/ GlaCallAlias(r) THEN r[1] ELSE NoProc
IsDownFor(m, ref) ==
  m.k = "info" /\ IsTup(m.msg, 5) /\ Elem(m.msg, 1) = MonTag(RefOf(ref)) /\ Elem(m.msg, 2) = ref

(* A call to a server on another node (step 117), as gen:do_call/4 makes   *)
(* it: a monitor of the server whose reference is an alias of the caller   *)
(* too ([alias: :demonitor]), the request as a message on its way, and the *)
(* caller waits for the reply, sent to the alias, or for the monitor's     *)
(* DOWN message. (far: the node the call went to, for {nodedown, Node}.)   *)
\* (async_signals: :all: what q sent to p before it ended is ahead of the
\* news of its death, the DOWN of a call's monitor and the answer of a start
\* that failed)
GlaMailBehind(q, p) == GlaMailTravels /\ \E d \in sys.doomed : d[3] = q /\ d[1] = p /\ d[4] = "mail"
FarWait(p)    == Calling(p) /\ "far" \in DOMAIN frame[p].wait
FarRef(p)     == TRef(frame[p].wait.ref[1], frame[p].wait.ref[2])
FarDownIdx(p) == FirstMatchIdx(mbox[p], LAMBDA m : IsDownFor(m, FarRef(p)))
\* The server of a call is gone: it is dead (a call on one node), or the
\* DOWN message of the call's monitor has arrived (between nodes: nothing
\* else is known of the other node).
CallGone(p)   == IF FarWait(p) THEN FarDownIdx(p) > 0 ELSE ~Alive(frame[p].wait.to) /\ ~GlaMailBehind(frame[p].wait.to, p)
\* A reply that arrives from another node is the caller's if the call's
\* alias is still one: the DOWN message of the monitor ends it (Reap,
\* Bury, LateDown), and so do the reply itself and the timeout
\* (sys.late). A reply to an alias that has ended is dropped.
FarReplyLands(q, ref) ==
  /\ ReplyLive(q, ref)
  /\ (FarWait(q) /\ frame[q].wait.ref = ref) => \E a \in sys.als : a.ref = ref
\* the place of a new signal of p to q among those on their way, in s
PosIn(s, p, q) ==
  LET gla_earlier == {d \in s.doomed : d[3] = p /\ d[1] = q}
  IN GapPos(s, p, q, IF gla_earlier = {} THEN 0
                     ELSE 1 + (CHOOSE d \in gla_earlier : \A e \in gla_earlier : d[5] >= e[5])[5])

(* A signal to a name of another node (step 119).                          *)
(*                                                                         *)
(* send, GenServer.cast and GenServer.call to {Name, Node}, and a monitor  *)
(* of it, name no process: the other node looks the name up when the       *)
(* signal arrives (the protocol's REG_SEND and MONITOR_P with a name). Such *)
(* an entry of sys.doomed has seven elements:                              *)
(*   <<carrier, payload, sender, kind, position, address, before>>         *)
(* and who gets it is decided when it arrives (ReapNamed): the process     *)
(* that has the name on that node then; nobody: a message is dropped, a    *)
(* monitor is answered with noproc.                                        *)
(*                                                                         *)
(* The carrier is not its receiver. It is a process of the node the        *)
(* address names, so that a link that goes and a node that stops find the  *)
(* entry as they find the others, and the entry has a place in the line of *)
(* its sender's signals to that process: the process that has the name     *)
(* when the signal is sent, else a fixed process of the node. (A node none *)
(* of the scenario's processes is on never has a process, or a name:       *)
(* NoProc, and the signal is not made. Spares are not taken for the fixed  *)
(* process: they are on a node only once they are started.)                *)
(*                                                                         *)
(* The order. Any process of the node may be the receiver, so the entry    *)
(* keeps its place among ALL the messages and monitor requests of its      *)
(* sender to that node: it arrives after those sent before it and before   *)
(* those sent after it (NotBefore). That is the order of the connection:   *)
(* what one process sends to one node, that node takes in in that order.   *)
(* The position says so for the carrier's line. For the other lines of the *)
(* sender to the node, `before` has <<receiver, k>>: the entries of that   *)
(* line at positions up to k were sent before this one (those of a line    *)
(* that is not listed were all sent after it). Passed keeps k in step with *)
(* the positions when an entry of the line leaves, and drops a pair that   *)
(* has nothing before it any more.                                         *)
(*                                                                         *)
(* A monitor of a pid of another node is such an entry too (step 120 for a *)
(* process that is gone, step 129 for every one): the request goes to that *)
(* node (MONITOR_P). Its address is the pid and its carrier the process    *)
(* the pid names, which is of that node: ReapNamed finds it, and it is     *)
(* monitored from then on, or it has ended, before the request was made or *)
(* since, and noproc goes back. A link that goes before that makes it      *)
(* noconnection.                                                           *)
FarName(p, t) == /\ GlaNodes # {} /\ IsTup(t, 2) /\ IsAtom(Elem(t, 1))
                 /\ Elem(t, 2) \in GlaNodes /\ Elem(t, 2) # NodeAt(p)
\* a pid of another node
FarPid(p, t) == GlaNodes # {} /\ IsPid(t) /\ Remote(p, PidOf(t))
\* the node a signal that is looked up on arrival goes to
SignalNode(s, t) == IF IsPid(t) THEN s.place[PidOf(t)] ELSE Elem(t, 2)
NameCarrier(s, p, t) ==
  LET h    == ResAt(p, t)
      base == {c \in Procs \ SpareSet : s.place[c] = Elem(t, 2)}
  IN  IF IsPid(t) THEN PidOf(t)
      ELSE IF h # NoProc /\ Alive(h) THEN h
      ELSE IF base # {} THEN CHOOSE c \in base : TRUE
      ELSE NoProc
\* what a process sends: messages, monitor requests, and (step 128) the
\* requests of a link and of its end, and the signal of Process.exit/2
Sent(d) == d[4] \in {"mail", "erpc", "monitor", "linkreq", "unlinkreq", "exit"}
NamedSignal(s, p, t, gla_payload, kind) ==
  LET c == NameCarrier(s, p, t)
      rest == {e \in s.doomed : e[3] = p /\ e[1] # c /\ Sent(e) /\ e[1] \in Procs /\ s.place[e[1]] = SignalNode(s, t)}
      line(q) == {e \in rest : e[1] = q}
      top(q) == (CHOOSE e \in line(q) : \A x \in line(q) : e[5] >= x[5])[5]
  IN  <<c, gla_payload, p, kind, PosIn(s, p, c), t, {<<q, top(q)>> : q \in {e[1] : e \in rest}}>>
\* an entry leaves the signals on their way: those behind it move up
\* (but not over the place of a request to disconnect: GlaGap)
Passed(D, d) ==
  LET up(k) == k < GlaGap \/ d[5] >= GlaGap
      moved == {IF e[1] = d[1] /\ e[3] = d[3] /\ e[5] > d[5] /\ up(e[5]) THEN [e EXCEPT ![5] = @ - 1] ELSE e : e \in D \ {d}}
      step(x) == {IF x[3] = d[3] /\ a[1] = d[1] /\ a[2] >= d[5] /\ up(a[2]) THEN <<a[1], a[2] - 1>> ELSE a : a \in x[7]}
      left(x) == {a \in step(x) : \E e \in moved : e[3] = x[3] /\ e[1] = a[1] /\ Sent(e) /\ e[5] <= a[2]}
  IN  {IF Len(x) = 7 THEN [x EXCEPT ![7] = left(x)] ELSE x : x \in moved}
\* d does not arrive before a signal to a name that its sender sent to
\* the node earlier
NotBefore(d) ==
  \A x \in sys.doomed :
    (Len(x) = 7 /\ x # d /\ x[3] = d[3] /\ x[1] # d[1] /\ d[1] \in Procs /\ NodeAt(x[1]) = NodeAt(d[1]))
      => \E a \in x[7] : a[1] = d[1] /\ d[5] <= a[2]
\* the monitor request with this reference that is on its way, taken away
Watching(d) == d[4] = "monitor" \/ (d[4] = "erpc" /\ d[2].watch /\ Alive(d[3]))
MonSignal(d, ref) == Len(d) = 7 /\ Watching(d) /\ RefOf(d[2]) = ref
DropMon(D, ref) ==
  LET ms == {d \in D : MonSignal(d, ref)}
  IN  IF ms = {} THEN D
      ELSE LET d == CHOOSE x \in ms : TRUE
           \* Abandoning a spawn request only abandons its answer.
           IN IF d[4] = "erpc" THEN (D \ {d}) \cup {[d EXCEPT ![2].watch = FALSE]}
              ELSE Passed(D, d)
\* demonitor (step 126): the monitor is the caller's until the caller has
\* taken in its DOWN message, so one that is on its way is dropped when it
\* arrives. (The caller does not wait for it, with :flush neither: it can
\* be behind a message that the dead process sent, which is lost or late.)
\* The reason alone cannot tell a broken connection from a process
\* exiting with that same reason. Keep the source until delivery.
SignalKind(d) == CASE d[4] = "cutexit" -> "farexit"
                   [] d[4] = "cutdown" -> "down"
                   [] OTHER -> d[4]
DownOnWay(p, d, ref) == d[1] = p /\ SignalKind(d) = "down" /\ IsDownFor(d[2], ref)
DropDown(D, p, ref) == LET ds == {d \in D : DownOnWay(p, d, ref)}
                       IN  IF ds = {} THEN D ELSE Passed(D, CHOOSE d \in ds : TRUE)
\* whether the monitor is there for demonitor/2 to remove
GlaMonitors(p, ref) ==
  \/ \E m \in sys.mons : m.ref = RefOf(ref) /\ m.by = p
  \/ \E d \in sys.doomed : (d[3] = p /\ MonSignal(d, RefOf(ref))) \/ DownOnWay(p, d, ref)
\* What demonitor/2 with info says of a monitor that is there: false for one
\* of {Name, Node} without a connection to that node, as it is while that is
\* being made (bif.c, demonitor: the node is looked up among the connected
\* ones). The monitor is gone and no DOWN comes, there as here.
GlaMonInfo(p, ref) ==
  /\ GlaMonitors(p, ref)
  /\ GlaNodes # {} =>
       LET objs == {m.obj : m \in {m \in sys.mons : m.ref = RefOf(ref) /\ m.by = p}}
                   \cup {d[6] : d \in {d \in sys.doomed : d[3] = p /\ Len(d) = 7 /\ MonSignal(d, RefOf(ref))}}
                   \cup {Elem(d[2].msg, 4) : d \in {d \in sys.doomed : DownOnWay(p, d, ref)}}
       IN  ~\E t \in objs : GlaNowhere(t) \/ (FarName(p, t) /\ {NodeAt(p), Elem(t, 2)} \notin sys.conn)
\* The mailbox q of p after the flush of demonitor/2. When the monitor was
\* there nothing is flushed. Else the first message {_, Ref, _, _, _} goes,
\* whatever its first element is (erts_internal:flush_monitor_messages/3).
GlaFlushed(q, p, ref) ==
  IF GlaMonitors(p, ref) THEN q
  ELSE LET i == FirstMatchIdx(q, LAMBDA m : /\ m.k = "info" /\ IsTup(m.msg, 5) /\ Elem(m.msg, 2) = ref
                                            /\ ("al" \in DOMAIN m => AliasOf(m.al) # NoProc))
       IN  IF i = 0 THEN q ELSE RemoveAt(q, i)
\* the monitor of a call to another node and its alias are taken away
\* (and the monitor request, when it is still on its way to a name, or
\* the DOWN message, when that is)
FarUnmon(s, ref) == [s EXCEPT !.mons = {m \in @ : m.ref # ref}, !.als = {a \in @ : a.ref # ref},
                              !.doomed = DropDown(DropMon(@, ref), ref[1], TRef(ref[1], ref[2]))]

\* the group leader of a node (see "Group leaders", below)
GlaIoAt(gla_n) == IF GlaNodes = {} THEN TPid("gla_io") ELSE TPid("gla_io@" \o gla_n.a)
IsIoLeader(t) == IF GlaNodes = {} THEN t = TPid("gla_io")
                 ELSE IsPid(t) /\ \E gla_n \in GlaNodes : PidOf(t) = "gla_io@" \o gla_n.a

(* A dead process whose death still has consequences to deliver. *)
Unburied(p) ==
  /\ ~Alive(p)
  /\ \/ DOMAIN heap[p].tabs # {}      \* its tables go to their heirs or are deleted
     \/ \E l \in sys.links : p \in l
     \/ \E h \in sys.flk : h[1] = p
     \/ \E m \in sys.mons : m.of = p \/ m.by = p
     \/ p \in sys.trap
     \* what it kept for itself, so that two states that differ only in
     \* what a dead process had are one
     \/ heap[p] # EmptyHeap
     \/ \E a \in sys.als : a.ref[1] = p
     \/ \E e \in sys.reg : e[2] = p
     \/ sys.sm[p] # [q |-> <<>>, post |-> <<>>]
     \/ \E e \in sys.rg : e.owner = p
     \/ \E e \in sys.rgk : e.owner = p
     \/ \E e \in sys.rgm : e.owner = p
     \/ \E e \in sys.pgs : e[2] = p
     \/ \E w \in sys.pgWatch : w.by = p
     \/ \E x \in sys.glCalls : x.by = p
     \/ \E e \in sys.gl : e.pid = p
     \/ \E e \in sys.ldr : e[1] = p /\ ~IsIoLeader(e[2])
     \* (sys.atag is not a reason: every call adds to it, and what a dead
     \* process's references were is kept anyway, in refc)
Settled == ~GnChanging /\ sys.connecting = {} /\ sys.doomed = {} /\ \A p \in Procs : ~Unburied(p)
\* Pending signals: <<destination, payload, sender, kind, position>>.
\* Mail after an exit waits behind it. Other destinations are independent.
Between(p, q) == {d \in sys.doomed : d[3] = p /\ d[1] = q}
\* nothing but messages (what a call of p that makes a signal of its own
\* need not wait for: it has its place behind them)
GlaOnlyMail(p, q) == GlaMailTravels /\ \A d \in Between(p, q) : d[4] = "mail"
HardDoom == {d \in sys.doomed : d[3] # d[1]}
MailboxReady(p) == Between(p, p) = {} /\ ~\E d \in sys.doomed : d[1] = p /\ d[4] = "link"
NoPendingExits == (\A q \in Procs : ~Unburied(q)) /\ ~\E d \in sys.doomed : d[4] = "link"
\* a dead process that still has tables, where others can tell (GlaTabsGo)
GlaTabsFirst(p) ==
  /\ GlaAsyncSignals /\ ~Alive(p) /\ DOMAIN heap[p].tabs # {}
  /\ GlaSharedEts \/ \E t \in DOMAIN heap[p].tabs : IsAtom(t)
CalmWith(gla_clear) == (GlaAsyncSignals /\ \A q \in Procs : ~GlaTabsFirst(q)) \/ gla_clear
Calm == CalmWith(NoPendingExits)
\* A timer that is due fires, and a registry and a :pg scope hear of a death,
\* whenever a process could take a step: nothing of that waits for what is on
\* its way, between nodes or inside one (step 216).
\* Time passes then too, but for clock: :quiet (what is on its way arrives
\* in no time).
GlaTimePasses == IF GlaClockQuiet THEN Settled ELSE Calm
(* What another node is told of a death (step 124). The DOWN message for a *)
(* process of another node, and the exit signal of a link to one, are on   *)
(* their way like a message: entries of sys.doomed from the process that   *)
(* ended (kind "down", and "farexit" for the link), which Bury makes       *)
(* with and without async_signals. Others run meanwhile: Calm does not     *)
(* wait for a "farexit" (it does for a "link", the exit signal that takes  *)
(* effect at once), and neither does the burial of another process. When   *)
(* the link between the nodes goes first (Disconnect, NodeDown) the        *)
(* watcher has noconnection: the monitor, or the link, is its node's until *)
(* the signal is in, and that noconnection is an entry of this shape too   *)
(* (Disconnect, NodeDown). link/1 and unlink/1 are signals on their way as *)
(* well: "Links between two nodes", below.                                 *)
FarNews(d) == /\ Len(d) = 5
              /\ d[4] \in {"farexit", "cutexit", "down", "cutdown"} /\ d[3] \in Procs /\ Remote(d[3], d[1])
(* A death does not wait for what is on its way between two nodes either   *)
(* (step 126): messages, requests, replies, monitor requests and their     *)
(* answers, whoever sent them (Bury). A link that goes can so lose the     *)
(* last message of a process behind its death, and a name can have another *)
(* process when a signal to it arrives. What the dead process sent stays   *)
(* ahead of its news: in the watcher's line by the position, and a signal  *)
(* to a name, whose receiver is not known yet, by NotBefore (LastNews).    *)
(* So does not for the exit signal of Process.exit/2 ("exit", step 128).   *)
(* A signal inside a node, an exit signal that takes effect at once        *)
(* ("link"), and :global's kill of the one that loses a name ("gnexit")    *)
(* still come before the burial.                                           *)
OnWire(d) == \/ FarNews(d)
             \/ d[4] \in {"mail", "erpc", "monitor", "down", "exit", "linkreq", "unlinkreq"} /\ d[3] \in Procs /\ Remote(d[3], d[1])
\* the news of a death that comes over the connection, so behind all that
\* process sent to the node. Only a notification made by the watcher's
\* own node can bypass those messages.
LastNews(d) == /\ FarNews(d)
               /\ d[4] \in {"farexit", "down"}
\* net_kernel: nodeup is delivered before any signal of the other node that
\* comes over the new connection. So nothing of a node arrives while a
\* process of the receiver's node has the nodeup of that node before it.
GlaAfterUp(d) ==
  (OnWire(d) /\ d[4] \notin {"cutexit", "cutdown"}) =>
              ~\E x \in sys.doomed :
                /\ x[1] = x[3] /\ x[4] = "mail" /\ Alive(x[1]) /\ NodeAt(x[1]) = NodeAt(d[1])
                /\ x[2].k = "info" /\ IsTuple(x[2].msg) /\ Len(x[2].msg.t) \in {2, 3}
                /\ Elem(x[2].msg, 1) = TAtom("nodeup") /\ Elem(x[2].msg, 2) = NodeAt(d[3])
\* what is on its way to q, which has ended, nobody gets, and a monitor
\* that q asked for is nobody's: they leave with the burial of q. (An
\* entry of seven elements that q carries stays: it is for who has the
\* name. A link that q is asked for stays too, to be answered with noproc,
\* and the end of one: see Unlinking.) The entries behind them need not wait
\* for them any more.
ForNobody(q, d) == \/ d[1] = q /\ Len(d) # 7 /\ OnWire(d) /\ d[4] \notin {"linkreq", "unlinkreq"}
                   \/ d[3] = q /\ Len(d) = 7 /\ d[4] = "monitor"
StillBefore(D) ==
  {IF Len(x) = 7
   THEN [x EXCEPT ![7] = {a \in @ : \E e \in D : e[3] = x[3] /\ e[1] = a[1] /\ Sent(e) /\ e[5] <= a[2]}]
   ELSE x : x \in D}
WithoutFor(D, q) ==
  LET gla_left == {d \in D : ~ForNobody(q, d)}
  IN  IF gla_left = D THEN D
      ELSE StillBefore(gla_left)
(* Links between two nodes (step 128), with and without async_signals.     *)
(* With async_signals, local link and unlink use the same requests (step   *)
(* 148). A link created by spawn_link starts with both ends in sys.links.  *)
(*                                                                         *)
(* On the BEAM each end has its own half of a link, and what the other end *)
(* is told of it is on its way like a message (OTP 28.5.0.1: bif.c         *)
(* link_opt and unlink_1; erl_proc_sig_queue.c handle_exit_signal and      *)
(* OP_LINK, OP_UNLINK, OP_UNLINK_ACK; dist.c DOP_LINK, DOP_UNLINK_ID).     *)
(* sys.flk has the halves, and sys.doomed two kinds of entries of five     *)
(* elements: "linkreq" and "unlinkreq", in the line of the one that calls  *)
(* link/1 or unlink/1 to the other.                                        *)
(*   link(q) by p: p has its half at once, and the request goes to q. With *)
(*     a half there already: nothing.                                      *)
(*   The request arrives (ReapLink): q has its half now. Where q is gone   *)
(*     its node answers noproc (a "farexit" in q's line to p). Where q has *)
(*     a half, or has taken its own away and p has not said yet that it    *)
(*     knows (below), it is dropped.                                       *)
(*   unlink(q) by p: p's half is gone at once, and nothing that q's end    *)
(*     makes of the link is p's any more; q has its half until the request *)
(*     arrives. So a link of the nodes that goes first ends q's half with  *)
(*     noconnection, though p has called unlink/1 before.                  *)
(*   An exit signal ("farexit") that arrives where there is no half is     *)
(*     dropped; else the half goes, and the process is told. A link that   *)
(*     was made again while the signal of the first one was on its way is  *)
(*     ended by it.                                                        *)
(*   A process that ends sends the exit signal to the other end of each    *)
(*     half it has (Bury); not over a connection that came after the half  *)
(*     (one with a noconnection on its way, CutHalf).                      *)
(*   The link between the nodes goes: the requests and the exit signals    *)
(*     on their way are lost, and whoever has a half has noconnection on   *)
(*     its way, and has the half until it arrives (link/1 does nothing     *)
(*     before that; unlink/1 drops both).                                  *)
(*                                                                         *)
(* The BEAM has an acknowledgement of unlink/1 (with an id): until p has   *)
(* it, p drops a request to link that q sent before it heard of p's        *)
(* unlink. Here p drops one while its own "unlinkreq" is on its way        *)
(* (Unlinking), and when that arrives the requests of q that are on their  *)
(* way to p then, all of them ahead of the acknowledgement, are marked     *)
(* (void); those q sends later are behind it and count. So no entry is     *)
(* needed for the acknowledgement. (A marked one still arrives: where p is *)
(* gone the answer is noproc all the same.)                                *)
(*                                                                         *)
(* node_steps: what p's code reads of its links (process_info) changes     *)
(* when a request arrives, and an exit signal can end p, so the steps of a *)
(* node are not taken together in a run that has such a link: it has one   *)
(* from the step that calls link/1 on (GlaNodeLinksOk, an invariant beside *)
(* GlaNodeStepsOk).                                                        *)
GlaNodeLinksOk == GlaNodeSteps => sys.flk = {}
CutHalf(d, p, q) == d[1] = p /\ d[3] = q /\ d[4] = "cutexit"
IsCut(p, q) == \E d \in sys.doomed : CutHalf(d, p, q)
Unlinking(p, q) == <<p, q>> \notin sys.flk /\ \E d \in sys.doomed : d[1] = q /\ d[3] = p /\ d[4] = "unlinkreq"
LinkValid == TAtom("link")
LinkVoid  == TAtom("void")
\* a request that was ahead of the end of its connection (CutLink)
LinkCut   == TAtom("cut")
\* what is on its way over a connection between two nodes
Wire(d) == OnWire(d) /\ d[4] \notin {"cutexit", "cutdown"}
\* the other ends of p's links (what process_info(self(), links) reads)
LinkedTo(p) ==
  IF sys.links = {} /\ sys.flk = {} THEN {}
  ELSE {q \in Procs : {p, q} \in sys.links \/ <<p, q>> \in sys.flk}
\* what is lost with a link between two nodes (of what is on its way over
\* it): nobody is told, but for what the end of the link itself makes
WireOnly(d) == d[4] \in {"mail", "erpc", "monitor", "linkreq", "unlinkreq", "exit", "farexit", "cutexit"}
\* a half of a link whose connection has gone
HalfLostAt(h, pos) == <<h[1], TAtom("noconnection"), h[2], "cutexit", pos>>
HalfLost(h) == HalfLostAt(h, 0)

LatePending == \E m \in sys.mons : m.of = NoProc /\ Alive(m.by)

(* Group leaders. Every process of a run starts with the same one, which  *)
(* is not a process of the model: it can be read, compared, kept and given *)
(* to group_leader/2, and nothing else (a message to it is an I/O request, *)
(* which the model does not have). A process started during the run has   *)
(* the leader of the process that started it.                              *)
\* With nodes: there is one on each, a process of that node (GlaIoAt). A
\* process that an erpc request starts has the leader of the caller.
Leader(p) == IF \E e \in sys.ldr : e[1] = p
             THEN (CHOOSE e \in sys.ldr : e[1] = p)[2] ELSE GlaIoAt(NodeAt(p))
\* (gla_n: the node of q)
WithLeader(s, q, l, gla_n) == [s EXCEPT !.ldr = {e \in @ : e[1] # q} \cup
                                        (IF l = GlaIoAt(gla_n) THEN {} ELSE {<<q, l>>})]

(* Result of a system call by p: a value for the continuation, the new     *)
(* sys and mailboxes; or an exit of p; or "not modelled".                  *)
\* (born, bfr: the process the call started and its first frame; hold: the
\* caller waits until that process has finished its init/1)
SysOk(v, s, mb) == [kind |-> "ok", val |-> v, sys |-> s, mb |-> mb, over |-> <<>>, refs |-> 0,
                    born |-> NoProc, bfr |-> NoneT, hold |-> FALSE,
                    \* (ins: rows the call puts into tables, <<table, row>>)
                    ins |-> <<>>]
SysEnq(v, s, mb, q, m) ==
  IF Len(mb[q]) >= MaxMailbox THEN [SysOk(v, s, mb) EXCEPT !.over = <<q>>]
  ELSE SysOk(v, s, [mb EXCEPT ![q] = Append(@, m)])
SysExit(reason) == [kind |-> "exit", reason |-> reason]
\* an exception in the caller, which a try around the call can catch
SysRaise(class, reason) == [kind |-> "raise", class |-> class, reason |-> reason]
SysBad == SysRaise(TAtom("error"), TAtom("badarg"))
SysUnsup(text) == [kind |-> "unsup", text |-> text]
OneRef(r) == [r EXCEPT !.refs = 1]
SignalPos(p, q) ==
  LET gla_earlier == Between(p, q)
      pos == IF gla_earlier = {} THEN 0
             ELSE 1 + (CHOOSE d \in gla_earlier : \A e \in gla_earlier : d[5] >= e[5])[5]
  IN GapPos(sys, p, q, pos)
Signal(p, q, gla_payload, kind) == <<q, gla_payload, p, kind, SignalPos(p, q)>>

\* As for a send, bound the line even in a loop of link and unlink.
LinkRequest(p, q, s, mb, kind) ==
  IF Cardinality(Between(p, q)) > MaxMailbox THEN [SysOk(True, s, mb) EXCEPT !.over = <<q>>]
  ELSE SysOk(True, [s EXCEPT !.doomed = @ \cup {Signal(p, q, LinkValid, kind)}], mb)

\* proc_lib:sync_start/2 calls unlink(Pid) for a start that gave no
\* process, before it kills one that timed out (kill_flush_EXIT/1) and
\* before it returns the error (flush_EXIT/1): the caller's half of the
\* link goes at once, whether the link is the pair of sys.links that the
\* start made or halves of sys.flk (the child called unlink/1 and link/1
\* in init/1, with async_signals), and the child is told. An exit signal
\* of that link that arrives later finds no half.
StartUnlinked(s, p, q) ==
  IF ~GlaAsyncSignals THEN [s EXCEPT !.links = @ \ {{p, q}}]
  ELSE LET gla_pair == {p, q} \in s.links
           gla_s == [s EXCEPT !.links = @ \ {{p, q}},
                              !.flk = (IF gla_pair THEN @ \cup {<<q, p>>} ELSE @) \ {<<p, q>>},
                              !.doomed = {d \in @ : ~(d[1] = p /\ d[3] = q /\ d[4] = "link")}]
       \* (also to a process that is gone: its node answers, and what it
       \* sent of the link before that is dropped where it arrives, ReapLink)
       IN IF gla_pair \/ <<p, q>> \in s.flk
          THEN [gla_s EXCEPT !.doomed = @ \cup {<<q, LinkValid, p, "unlinkreq", PosIn(gla_s, p, q)>>}]
          ELSE gla_s

\* The entries of a registry as lookup/2 gives them: {pid, value}, in the
\* order they were registered (n: the place of an entry among those of
\* its registry, 0 the oldest; RgPack closes the gaps a removal leaves).
RECURSIVE RgSeq(_)
RgSeq(S) == IF S = {} THEN <<>>
            ELSE LET e == CHOOSE e \in S : \A f \in S : e.n <= f.n
                 IN  <<TTup(<<TPid(e.pid), e.val>>)>> \o RgSeq(S \ {e})
RECURSIVE RgKeys(_)
RgKeys(S) == IF S = {} THEN <<>>      \* keys/2: the newest first
             ELSE LET e == CHOOSE e \in S : \A f \in S : e.n >= f.n
                  IN  <<e.key>> \o RgKeys(S \ {e})
RgPack(S) == {[e EXCEPT !.n = Cardinality({f \in S : f.reg = e.reg /\ f.n < e.n})] : e \in S}
RgPidRow(s, reg, key, pid, gla_owner) == [reg |-> reg, key |-> key, pid |-> pid, owner |-> gla_owner,
                                      n |-> Cardinality({e \in s : e.reg = reg})]
RgNext(reg) == Cardinality({f \in sys.rg : f.reg = reg})
\* pg: <<scope, group, pid, n>>, the newest member of a group first
RECURSIVE PgSeq(_)
PgSeq(S) == IF S = {} THEN <<>>
            ELSE LET e == CHOOSE e \in S : \A f \in S : e[4] >= f[4]
                 IN  <<TPid(e[3])>> \o PgSeq(S \ {e})
PgPack(S) == {<<e[1], e[2], e[3],
                Cardinality({f \in S : f[1] = e[1] /\ f[2] = e[2] /\ f[4] < e[4]})>> : e \in S}

PgOwners(s) == {e[2] : e \in s.pgs}
PgScope(p, name) == LET scopes == {e \in sys.pgs : e[1] = name /\ Alive(e[2]) /\ ~Remote(p, e[2])}
                    IN IF scopes = {} THEN NoProc ELSE (CHOOSE e \in scopes : TRUE)[2]
PgLocal(s, q) == {e \in s.pg : e[1] = q}
\* The other nodes, and what the scopes of the same name on one of them
\* have while q's node is connected to it. (A scope tells its peers of
\* its own members: what it knows of a third node's it does not pass on.)
PgFar(s, q) == GlaNodes \ {s.place[q]}
PgPeer(s, q, n) ==
  IF {s.place[q], n} \notin s.conn THEN {}
  ELSE LET name == (CHOOSE e \in s.pgs : e[2] = q)[1]
           others == {e[2] : e \in {e \in s.pgs : e[1] = name /\ s.place[e[2]] = n}}
       IN {e \in s.pg : e[1] \in others}

\* A scope prepends joins in the order it processes them. Delivering
\* an update from a peer keeps the entries of everybody else in their
\* places. (gla_own: the scopes the rows are the entries of -- the scope
\* itself, or the processes of the node an update comes from.)
PgKey(e) == <<e[1], e[2], e[3]>>
PgMerge(old, rows, gla_own) ==
  LET keys == {PgKey(e) : e \in rows}
      kept == {e \in old : e[1] \notin gla_own \/ PgKey(e) \in keys}
      prior == {PgKey(e) : e \in kept}
      new == {e \in rows : PgKey(e) \notin prior}
      earlier(e, S) == Cardinality({f \in S : f[2] = e[2] /\ f[4] < e[4]})
  IN {[e EXCEPT ![4] = earlier(e, kept)] : e \in kept} \cup
     {[e EXCEPT ![4] = Cardinality({f \in kept : f[2] = e[2]}) + earlier(e, new)] : e \in new}

PgWatch(p, scope, rows, gla_hollow, what, mb) ==
  LET ref == TRef(p, refc[p])
      w == [by |-> p, scope |-> scope, what |-> what, ref |-> ref]
      members(g) == TList(PgSeq({e \in rows : e[2] = g}))
      value == IF what = TAtom("scope") THEN TMap([g \in {e[2] : e \in rows} \cup gla_hollow |-> members(g)])
               ELSE members(Elem(what, 2))
  IN IF \E x \in sys.pgWatch : x.scope = scope /\ x.by = p /\ x.what = what
     THEN SysUnsup("duplicate pg monitor of a group or scope")
     ELSE OneRef(SysOk(TTup(<<ref, value>>), [sys EXCEPT !.pgWatch = @ \cup {w}], mb))

\* A scope sends to its scope monitors before the monitors of the group.
\* With at most one of each per subscriber the order within a set is immaterial.
RECURSIVE PgSend(_, _, _, _, _)
PgSend(r, watchers, action, gla_group, pids) ==
  IF watchers = {} \/ r.over # <<>> THEN r
  ELSE LET w == CHOOSE x \in watchers : TRUE
           msg == Info(TTup(<<w.ref, TAtom(action), gla_group, TList(pids)>>))
           next == SysEnq(r.val, r.sys, r.mb, w.by, msg)
       IN PgSend(next, watchers \ {w}, action, gla_group, pids)
PgNotify(r, scope, action, gla_group, pids) ==
  IF sys.pgWatch = {} THEN r
  ELSE LET interested(what) == {w \in sys.pgWatch : w.scope = scope /\ Alive(w.by) /\ w.what = what}
           gla_first == PgSend(r, interested(TAtom("scope")), action, gla_group, pids)
       IN PgSend(gla_first, interested(TTup(<<TAtom("group"), gla_group>>)), action, gla_group, pids)

\* does somebody watch the group g of q's scope?
PgWatched(q, g) == \E w \in sys.pgWatch : w.scope = q /\ (w.what = TAtom("scope") \/ w.what = TTup(<<TAtom("group"), g>>))

\* The order of the members that come from another node.
\*
\* A scope that is asked by another one (`discover`: when a scope starts,
\* when a link is made) answers with all its members. On OTP 27 and 28 it
\* makes the list of each group from a map with the processes as keys
\* (all_local_pids/1 of pg.erl), so the list has the order of the map: up
\* to 32 processes the highest pid first, above that the order of a hash.
\* How they joined does not matter. OTP 29 keeps the order of the joins.
\* A join of which the other scope is told by itself has its own order.
\*
\* Nothing says which of two pids is the higher one: a number is used
\* again. So each order is explored, but it is one order for the run: two
\* groups of a node, and two nodes that are told of them, have the same.
\* sys.pg_order has the part of it that made a difference so far: <<a, b>>
\* if a comes before b in such a list. It is transitively closed.
\*
\* The order is chosen when somebody can tell it, and no sooner. Until then
\* the members of an answer have one position in `seen`, a tie: they stand
\* in the order of the pids, whatever that is. What chooses it:
\*   - a process that gets the list (pg_members, the snapshot of pg_watch),
\*   - an answer with members of a group that is watched: the watcher is
\*     told a list, now or when the other node is gone,
\*   - an answer that replaces a list if it has another order, where that
\*     moves the members before those of other nodes (PgUnsure).
\* A call of get_members whose list goes only into something that gives the
\* same for every order (its length, a sort: the compiler's pg_readers)
\* is pg_members_any. In code that has no other, nobody can tell an order at all:
\* GlaPgOrdered is FALSE, and `seen` does not keep that of the joins of
\* another node either (PgKeep).
\* (GlaPgEager, for tests: each order is chosen when the answer comes, and
\* pg_members_any is pg_members.)
RECURSIVE PgLines(_, _)
PgLines(S, gla_ord) ==      \* the elements of S in each order that gla_ord allows
  IF S = {} THEN {<<>>}
  ELSE UNION {{<<x>> \o rest : rest \in PgLines(S \ {x}, gla_ord)} : x \in {x \in S : \A y \in S : <<y, x>> \notin gla_ord}}
PgPut(gla_ord, line) ==
  LET before(a) == {i \in 1..Len(line) : a = line[i] \/ <<a, line[i]>> \in gla_ord}
      after(b) == {i \in 1..Len(line) : b = line[i] \/ <<line[i], b>> \in gla_ord}
      gla_line == {line[i] : i \in 1..Len(line)}
      who == gla_line \cup UNION {{e[1], e[2]} : e \in gla_ord}
  IN \* (no others: the order of the line is all there is)
     IF who = gla_line THEN UNION {{<<line[i], line[j]>> : j \in (i + 1)..Len(line)} : i \in 1..Len(line)}
     ELSE gla_ord \cup {e \in who \X who : e[1] # e[2] /\ \E i \in before(e[1]), j \in after(e[2]) : i <= j}
\* the processes of each group with more than one in rows (of one node)
PgMany(rows) == {S \in {{f[3] : f \in {f \in rows : f[2] = e[2]}} : e \in rows} : Cardinality(S) > 1}
RECURSIVE PgOrders(_, _)
PgOrders(gla_ord, gla_many) ==
  IF gla_many = {} THEN {gla_ord}
  ELSE LET S == CHOOSE S \in gla_many : TRUE
       IN UNION {PgOrders(PgPut(gla_ord, line), gla_many \ {S}) : line \in PgLines(S, gla_ord)}
\* pg_order: :by_start assumes one of the orders: who was started last has
\* the highest pid, so it comes first. PidRank is the order of the starts:
\* the processes of the scenario, then the Spares, which are taken in their
\* order and never again. So there is nothing to keep in sys.pg_order.
PgAnswerOrders(gla_many) ==
  IF GlaPgByStart THEN {{e \in (UNION gla_many) \X (UNION gla_many) : PidRank(e[1]) > PidRank(e[2])}}
  ELSE PgOrders(sys.pg_order, gla_many)
PgKnown(gla_ord) == IF GlaPgByStart \/ gla_ord = sys.pg_order THEN sys ELSE [sys EXCEPT !.pg_order = gla_ord]
PgSorted(rows, gla_ord) ==
  {[e EXCEPT ![4] = Cardinality({f \in rows : f[2] = e[2] /\ <<e[3], f[3]>> \in gla_ord})] : e \in rows}
\* An answer is in the queue without an order: all positions are 0.
PgAnswer(rows) == IF GlaOtp >= 29 THEN rows ELSE {[e EXCEPT ![4] = 0] : e \in rows}
PgNoOrder(rows) == \E e, f \in rows : e[2] = f[2] /\ e[4] = f[4] /\ e[3] # f[3]

GlaPgFlat == ~GlaPgOrdered /\ ~GlaPgEager
GlaPgLazy == GlaPgOrdered /\ ~GlaPgEager /\ ~GlaPgByStart
\* rows, with the ties in order that gla_ord decides. (One that it decides in
\* part stays: so what is known of the order is written in one way.)
PgTie(rows, e) == {f \in rows : f[2] = e[2] /\ f[4] = e[4]}
PgSettle(rows, gla_ord) ==
  {LET gla_tie == PgTie(rows, e)
   IN IF \A x, y \in gla_tie : x[3] = y[3] \/ <<x[3], y[3]>> \in gla_ord \/ <<y[3], x[3]>> \in gla_ord
      THEN [e EXCEPT ![4] = @ + Cardinality({f \in gla_tie : <<e[3], f[3]>> \in gla_ord})]
      ELSE e : e \in rows}
\* `seen`, where nobody can tell an order, is one tie for each group. (That of
\* the scope's own members is in sys.pg: get_local_members has it from there.)
PgKeep(rows, gla_ord) ==
  IF GlaPgFlat THEN {[e EXCEPT ![4] = 0] : e \in rows} ELSE IF GlaPgLazy THEN PgSettle(rows, gla_ord) ELSE rows
PgReordered(rows, gla_ord) == IF GlaPgLazy THEN PgSettle(PgAnswer(rows), gla_ord) ELSE PgSorted(rows, gla_ord)
\* for which processes an answer chooses the order when it is taken: those
\* of the groups with gla_now(group)
PgChosen(rows, gla_now(_)) ==
  IF GlaPgFlat THEN {} ELSE IF GlaPgLazy THEN PgMany({e \in rows : gla_now(e[2])}) ELSE PgMany(rows)

\* pg_members and pg_watch: one result for each order of the ties in the
\* list. The choice holds for the run (sys.pg_order).
PgAnySeq(rows) == [i \in 1..Cardinality(rows) |->
                     TPid(CHOOSE p \in {e[3] : e \in rows} : Cardinality({e \in rows : PidRank(e[3]) < PidRank(p)}) = i - 1)]
PgSeen(scope) == IF GlaNodes = {} THEN PgLocal(sys, scope) ELSE pgNet[scope].seen
PgReadOrders(p, op, g2) ==
  IF ~GlaPgLazy \/ GlaNodes = {} \/ op \notin {"pg_members", "pg_watch"} THEN {sys.pg_order}
  ELSE LET scope == PgScope(p, g2[1])
           gla_all == op = "pg_watch" /\ g2[2] = TAtom("scope")
           rows == IF scope = NoProc THEN {}
                   ELSE {e \in PgSeen(scope) : gla_all \/ e[2] = (IF op = "pg_watch" THEN Elem(g2[2], 2) ELSE g2[2])}
       IN PgOrders(sys.pg_order, {S \in {{f[3] : f \in PgTie(rows, e)} : e \in rows} : Cardinality(S) > 1})
PgRead(p, op, g2, mb, gla_ord) ==
  LET scope == PgScope(p, g2[1])
      rows == PgSettle(PgSeen(scope), gla_ord)
      r == IF op = "pg_watch" THEN PgWatch(p, scope, rows, pgNet[scope].pg_hollow, g2[2], mb)
           ELSE SysOk(TList(PgSeq({e \in rows : e[2] = g2[2]})), sys, mb)
  IN IF r.kind = "ok" THEN [r EXCEPT !.sys.pg_order = gla_ord] ELSE r

\* What q's scope can make of the k-th news in its queue: [rows, gla_ord].
\* gla_loose: it can be a join of which it is told as such, or the answer.
PgNews(q, rows, k, gla_loose) ==
  LET gla_many == IF GlaOtp >= 29 THEN {} ELSE PgMany(rows)
      gla_given == [rows |-> rows, gla_ord |-> sys.pg_order]
      gla_told(g) == PgWatched(q, g)
      gla_answers(gla_any) == {[rows |-> PgReordered(rows, gla_ord), gla_ord |-> gla_ord] :
                                 gla_ord \in PgAnswerOrders(PgChosen(rows, gla_told))}
  IN IF gla_many = {} \/ GlaPgFlat THEN {gla_given}
     ELSE IF k > 1 \/ PgNoOrder(rows) THEN gla_answers(0)
     ELSE IF gla_loose THEN {gla_given} \cup {x \in gla_answers(0) : x.rows # rows}
     ELSE {gla_given}

\* The meeting of two scopes. The one that starts asks the scopes that are
\* there (`discover`). A scope that is asked answers with all its members
\* and, if it does not know who asks, asks back: two messages, one behind
\* the other. From the first one on the other scope knows it, and tells it
\* of each join and leave. It answers when it gets the second. So of the
\* members of a scope n that started when q's was there, q's is told
\*   - in the answer, of those that came before n's scope had the first
\*     message, and of what they come to (two joins are one message, and
\*     nothing is said of one who has left again),
\*   - of the joins and leaves between the two messages, one by one, before
\*     the answer (it knows none of the others then),
\*   - of the rest one by one.
\* Where a link is made, each scope is told of it before anything that
\* comes over it (net_kernel:monitor_nodes/1) and asks by itself, first of
\* all: there is no such time in between. The same holds for the members of
\* the older scope, which gets the question of the new one first.
\*
\* These messages are no steps. The updates of a scope are in the queue as
\* <<kind, members, list>>, and what they were is decided when they are taken
\* (PgTakes). The kind is what is certain when the update is made:
\*   0  the scope may not know q's yet
\*   1  as 0, and once it knows it, it may not have been asked back
\*   2  it knows q's, and may not have been asked back
\*   3  it knows q's and has answered, or that makes no difference
\*   4  no update: the scope, or the link to it, has ended
\* (list: that of a leave, where it says more than who left.)
\* pgNet[q].pg_meet[n]:
\*   met      q's scope knows that of n for certain
\*   pg_asks  q's scope may still be asked back by that of n
\*   pg_held  between the two messages: all members of n, if q's scope has
\*            not been told of some of them (the answer is on its way)
\*   pg_list  OTP 29: the members of n in the order of n's scope, where
\*            q's has another one. They leave in that order (PgDown)
PgMates(s, q, n) == LET name == (CHOOSE e \in s.pgs : e[2] = q)[1]
                    IN {e[2] : e \in {e \in s.pgs : e[1] = name /\ s.place[e[2]] = n}}
PgStrangers == [met |-> FALSE, pg_asks |-> FALSE, pg_held |-> {}, pg_list |-> {}]
PgMeet(s, q, n, m) ==
  LET gla_linked(c) == {s.place[q], n} \in c
      gla_mates == PgMates(s, q, n)
  IN IF q \notin PgOwners(sys) THEN [PgStrangers EXCEPT !.pg_asks = gla_linked(s.conn) /\ gla_mates # {}]
     ELSE IF gla_linked(s.conn) # gla_linked(sys.conn) THEN [PgStrangers EXCEPT !.pg_list = m.pg_list]
     ELSE IF PgMates(sys, q, n) # gla_mates THEN [m EXCEPT !.met = FALSE, !.pg_asks = FALSE]
     ELSE m
PgKind(s, q, n, m) ==
  LET gla_mates == IF q \in PgOwners(sys) /\ {s.place[q], n} \in sys.conn
                   THEN PgMates(s, q, n) \cap DOMAIN pgNet ELSE {}
      gla_other == IF gla_mates = {} THEN PgStrangers ELSE pgNet[CHOOSE x \in gla_mates : TRUE].pg_meet[s.place[q]]
  IN IF m.met THEN IF m.pg_held # {} /\ gla_other.pg_asks THEN 2 ELSE 3
     ELSE IF gla_other.pg_asks THEN IF gla_other.met THEN 2 ELSE 1
     ELSE IF gla_other.met \/ ~(GlaPgWatched \/ m.pg_asks) THEN 3 ELSE 0
\* the list of a leave, where it is not just the one who left
PgSaid(s, before, after) ==
  IF s.pg_said = <<>> THEN <<>>
  ELSE LET gla_gone == before \ {e \in before : \E f \in after : PgKey(f) = PgKey(e)}
           gla_named == {PidOf(s.pg_said[3][i]) : i \in 1..Len(s.pg_said[3])}
       IN IF gla_gone # {} /\ gla_gone = {e \in before : e[1] = s.pg_said[1] /\ e[2] = s.pg_said[2] /\ e[3] \in gla_named}
          THEN s.pg_said[3] ELSE <<>>

PgIdle(q) == \A n \in DOMAIN pgNet[q].pending : pgNet[q].pending[n] = <<>> /\ pgNet[q].pg_meet[n].pg_held = {}
PgNext(s, q) ==
  LET old == IF q \in DOMAIN pgNet THEN pgNet[q]
             ELSE [seen |-> {}, pending |-> [n \in PgFar(s, q) |-> <<>>],
                   pg_meet |-> [n \in PgFar(s, q) |-> PgStrangers], pg_hollow |-> {}]
      from(n) ==
        LET before == IF q \in PgOwners(sys) THEN PgPeer(sys, q, n) ELSE {}
            after == PgPeer(s, q, n)
            drop == {s.place[q], n} \in sys.conn /\ {s.place[q], n} \notin s.conn
            m == PgMeet(s, q, n, old.pg_meet[n])
        IN IF drop THEN IF \E e \in old.seen : s.place[e[1]] = n THEN <<<<4, {}, <<>>>>>> ELSE <<>>
           ELSE IF before = after THEN old.pending[n]
           ELSE IF q \in PgOwners(sys) /\ PgMates(sys, q, n) \ PgMates(s, q, n) # {} THEN Append(old.pending[n], <<4, {}, <<>>>>)
           \* (q's scope or the link is new: what it is told is an answer)
           ELSE Append(old.pending[n], <<PgKind(s, q, n, m),
                                         IF q \in PgOwners(sys) /\ {s.place[q], n} \in sys.conn THEN after ELSE PgAnswer(after),
                                         PgSaid(s, before, after)>>)
  IN [seen |-> PgKeep(PgMerge(old.seen, PgLocal(s, q), {q}), s.pg_order), pending |-> [n \in PgFar(s, q) |-> from(n)],
      pg_meet |-> [n \in PgFar(s, q) |-> PgMeet(s, q, n, old.pg_meet[n])],
      pg_hollow |-> old.pg_hollow \ {e[2] : e \in PgLocal(s, q)}]

\* start_timer(Time, Dest, Msg, [{abs, true}]): Time is a point in time
\* (of several the last counts, anything else in the list is a badarg)
TimerOptsOk(g2) == Len(g2) = 4 => /\ IsList(g2[4])
                                  /\ \A i \in 1..Len(g2[4].l) : IsTagged(g2[4].l[i], 2, "abs") /\ IsBool(Elem(g2[4].l[i], 2))
TimerAbs(g2) == Len(g2) = 4 /\ g2[4].l # <<>> /\ Elem(g2[4].l[Len(g2[4].l)], 2) = True
\* On a new connection every name server has the notification of the
\* old one's end in its mailbox, before anything that comes over the
\* new one: the locks of the holders it lost are gone by then.
HeldAcross(e, gla_lk) == {e.site, NodeAt(e.pid)} = gla_lk
Noticed(locks, gla_lk) == {e \in locks : ~e.gone \/ ~HeldAcross(e, gla_lk)}
\* All scenario connections are visible. As in nodes/0, peers are in
\* term order. With :this, the local name comes last (dist.c, nodes).
ListNodes(p, args, mb) ==
  LET arg == IF args = <<>> THEN TAtom("visible") ELSE args[1]
      types == IF IsList(arg) THEN {arg.l[i] : i \in 1..Len(arg.l)} ELSE {arg}
      peers == IF types \cap {TAtom("connected"), TAtom("visible")} = {} THEN {}
               ELSE {n \in GlaNodes : n # NodeAt(p) /\ {n, NodeAt(p)} \in sys.conn}
  IN IF ~(types \subseteq {TAtom("this"), TAtom("visible"), TAtom("connected"), TAtom("hidden"), TAtom("known")})
     THEN SysBad
     ELSE IF TAtom("known") \in types THEN SysUnsup("nodes(:known) includes remembered nodes")
     ELSE SysOk(TList(NodeSeq(peers) \o (IF TAtom("this") \in types THEN <<NodeAt(p)>> ELSE <<>>)), sys, mb)

\* monitor_nodes/1 sends pairs. With a node_type option the third
\* element gives the actual type, even for an :all subscription.
WatchingNodes(p) == \E sub \in sys.nmon : sub[1] = p
MonitorNodes(p, args, mb) ==
  LET opts == IF Len(args) = 1 THEN Nil ELSE args[2]
      sub == <<p, opts>>
  IN IF opts # Nil /\ ~(\E t \in {"visible", "hidden", "all"} :
                         opts = TList(<<TTup(<<TAtom("node_type"), TAtom(t)>>)>>))
     THEN SysUnsup("net_kernel:monitor_nodes/2 with options other than node_type is not modelled")
     ELSE IF args[1] = True /\ \E x \in sys.nodemon : x[1] = p
     THEN SysUnsup("net_kernel:monitor_nodes/1 and monitor_node/2 in one process are not modelled")
     ELSE IF args[1] = True
     THEN IF WatchingNodes(p) THEN SysUnsup("a second net_kernel:monitor_nodes(true) of one process is not modelled")
          ELSE SysOk(TAtom("ok"), [sys EXCEPT !.nmon = @ \cup {sub}], mb)
     ELSE IF args[1] = False THEN SysOk(TAtom("ok"), [sys EXCEPT !.nmon = @ \ {sub}], mb)
     ELSE SysUnsup("net_kernel:monitor_nodes/1 with an argument that is no boolean")

NodeNews(tag, e) ==
  LET visible == TList(<<TTup(<<TAtom("node_type"), TAtom("visible")>>)>>)
      hidden == TList(<<TTup(<<TAtom("node_type"), TAtom("hidden")>>)>>)
      news(q, opts) == TTup(<<TAtom(tag), CHOOSE n \in e : n # NodeAt(q)>> \o
                              (IF opts = Nil THEN <<>> ELSE <<visible>>))
  IN IF tag = "nodeup" /\ e \in sys.conn THEN {}
     ELSE {Signal(x[1], x[1], Info(news(x[1], x[2])), "mail") :
             x \in {sub \in sys.nmon : Alive(sub[1]) /\ NodeAt(sub[1]) \in e /\ sub[2] # hidden}}
\* erlang:monitor_node(Node, true): one {nodedown, Node} when the link goes
NodeDowns(e) == {Signal(x[1], x[1], Info(TTup(<<TAtom("nodedown"), x[2]>>)), "mail") :
                   x \in {x \in sys.nodemon : Alive(x[1]) /\ {NodeAt(x[1]), x[2]} = e}}
\* The link e is there (again).
Connect(s, e) == [s EXCEPT !.conn = @ \cup {e}, !.connecting = @ \ {e}, !.gl = Noticed(@, e),
                           !.gnFresh = IF GnShared /\ e \notin s.conn /\ ~NodeLost(s) THEN @ \cup GnPairs(e) ELSE @,
                           !.doomed = @ \cup NodeNews("nodeup", e)]
\* Registration transactions serialize writers. ETS readers can see
\* their server's change before the registrar has all the replies.
GnBegin(p, name, q, method, mb) ==
  LET sites == GnSites(p)
      \* (held: where the registrar has global's lock)
      w == [by |-> p, name |-> name, pid |-> q, method |-> method, todo |-> sites, held |-> sites, cut |-> {},
            \* (asked: the nodes that are asked to delete the lock at the end)
            asked |-> sites \ {NodeAt(p)}]
      s == IF q # NoProc /\ Remote(p, q) THEN Dial(sys, NodeAt(p), NodeAt(q)) ELSE sys
  IN IF Cardinality(sites) = 1
     THEN SysOk(TAtom("yes"), [s EXCEPT !.gn = GnUpdate(@, sites, name, q, method), !.gnReach = GnReleased(@, sites)], mb)
     ELSE SysOk(TAtom("pending"), [s EXCEPT !.gnWrites = @ \cup {w}, !.gnReach = GnReleased(@, sites)], mb)

\* a DOWN message that is lost with the link: noconnection
FarCut(d) == [d EXCEPT ![2] = DownMsg(RefOf(Elem(@.msg, 2)), Elem(@.msg, 4), TAtom("noconnection")), ![4] = "cutdown"]

\* The link gla_lk goes. Each of its two name servers has a nodedown to
\* handle (GnNodedown): until then the other node is in its `known`.
\* closer is the node that closes the connection because global asked it
\* to (remove_connection), or Nil. What its processes had sent, of every
\* kind, is in the connection before it is closed and arrives, in its
\* order and before the noconnection that the other node makes. What was
\* sent to it before the request has arrived (GnCut waits for it) and
\* what was sent later is lost. A monitor it asked for ends with
\* noconnection on its own node.
\* A name server cancels its resolver process when the session goes
\* (global:cancel_locker). exchange_names calls resolve_it by rpc on the
\* node of the smaller side's owner. Only a local call runs in the
\* resolver process. A remote worker can finish its effects after the
\* cut, but must never decide this or a later exchange.
GnCancel(s) ==
  LET q == s.gnResolver.worker
  IN IF q = NoProc THEN s
     ELSE [s EXCEPT !.gnResolver = [worker |-> NoProc],
                    !.gn_abort = IF Alive(q) /\ NodeAt(q) = GnLo(s.gnEx.edge) THEN @ \cup {q} ELSE @]
GnBreak(lk) ==
  LET gla_job == sys.gnResolver
  IN IF gla_job.worker = NoProc THEN sys
     ELSE IF lk = sys.gnEx.edge THEN GnCancel(sys)
     ELSE IF lk = {GnLo(sys.gnEx.edge), NodeAt(gla_job.worker)}
     THEN \* The RPC failed but the exchange continues: the badrpc
          \* clause of exchange_names takes the other side's name.
          [sys EXCEPT !.gnResolver = [worker |-> NoProc],
                      !.gnEx.dec = @ \cup {[name |-> gla_job.name, pid |-> gla_job.hi.pid, method |-> gla_job.hi.method]}]
     ELSE sys

CutLink(gla_lk, closer) ==
  LET conns == sys.conn \ {gla_lk}
      \* (a monitor of a pid of the other node whose process was gone
      \* is not in sys.mons: it is in gla_pend or gla_back, step 120)
      mons == {m \in sys.mons : Across(gla_lk, m.by, m.of)}
      \* (a monitor of a name that is on its way, or whose noproc is on
      \* its way back: noconnection, as for a monitor that is there)
      gla_pend == {d \in sys.doomed : Len(d) = 7 /\ Watching(d) /\ Across(gla_lk, d[3], d[1])}
      gla_kept == IF closer = Nil THEN {}
                  ELSE {d \in sys.doomed : Wire(d) /\ Across(gla_lk, d[3], d[1]) /\ NodeAt(d[3]) = closer /\ d[4] # "monitor"}
      gla_back == {d \in sys.doomed : Len(d) = 6 /\ Across(gla_lk, d[3], d[1])} \ gla_kept
      \* (what the end of the link makes comes behind what is kept)
      behind(p, q) == LET ks == {d[5] : d \in {d \in gla_kept : d[3] = p /\ d[1] = q}}
                      IN IF ks = {} THEN 0 ELSE 1 + (CHOOSE k \in ks : \A l \in ks : k >= l)
      \* (a request to link that is kept gives the other end its half,
      \* which then ends as the halves that are there)
      asked(d) == d[4] = "linkreq" /\ d[2] = LinkValid
      \* (nobody waits any more for the answer of an erpc request)
      late(d) == IF asked(d) THEN [d EXCEPT ![2] = LinkCut]
                 ELSE IF d[4] = "erpc" THEN [d EXCEPT ![2].watch = FALSE] ELSE d
      \* (the DOWN message of a death that is on its way over the link
      \* (Bury): it is lost with the connection, the
      \* monitor is still the watcher's node's, and that node ends it
      \* with noconnection, step 122. One that has arrived is in the
      \* mailbox with the reason of the death. A noconnection that an
      \* earlier end of the link made is such an entry too and stays
      \* what it is. The exit signal of a link is lost, WireOnly, and
      \* each half of a link has its noconnection, step 128.)
      gla_late == {d \in sys.doomed : FarNews(d) /\ d[4] = "down" /\ Across(gla_lk, d[3], d[1])} \ gla_kept
      down == {<<m.by, DownMsg(m.ref, m.obj, TAtom("noconnection")), m.of, "cutdown", 1 + behind(m.of, m.by)>> : m \in mons}
                \cup {<<d[3], DownMsg(RefOf(d[2]), d[6], TAtom("noconnection")), d[1], "cutdown", 1 + behind(d[1], d[3])>> : d \in gla_pend}
                \cup {<<d[1], DownMsg(RefOf(Elem(d[2].msg, 2)), d[6], TAtom("noconnection")), d[3], "cutdown", 1 + behind(d[3], d[1])>> : d \in gla_back}
      \* (the kill of a resolver, or the call for it, unless the node it is
      \* sent from closes the connection: then it is there before)
      gla_nokill(d) == GnKillOver(d, gla_lk) /\ (closer = Nil \/ NodeAt(d[1]) = closer)
      halves == {h \in sys.flk : Across(gla_lk, h[1], h[2])} \cup {<<d[1], d[3]>> : d \in {d \in gla_kept : asked(d)}}
      lost == {HalfLostAt(h, behind(h[2], h[1])) : h \in {h \in halves : Alive(h[1])}}
      wires == {IF d \in gla_late THEN FarCut(d) ELSE IF d \in gla_kept THEN late(d) ELSE d :
                  d \in {d \in sys.doomed \ gla_back : (~WireOnly(d) \/ ~Across(gla_lk, d[3], d[1]) \/ d \in gla_kept) /\ ~gla_nokill(d)}}
      signals == (IF gla_kept = {} THEN wires ELSE StillBefore(wires))
                   \cup lost \cup down \cup NodeNews("nodedown", gla_lk) \cup NodeDowns(gla_lk)
      gla_told == GnLateCut(sys.gnEx, gla_lk, closer)
      \* (a nodedown that changes nothing, of a node that is no
      \* longer listed and whose removal was asked for or is not
      \* reported, is not kept: it could only hold others up)
      gla_downs == IF GnShared THEN sys.gnDowns \cup {d \in GnPairs(gla_lk) : \/ d \in sys.gnKnown \/ ~GnQuietDown(d)
                                                                          \/ GnDecided(sys.gnEx, gla_lk)
                                                                          \/ \E gla_l \in gla_told : gla_l.gn_at = d[1] /\ gla_l.from = d[2]} ELSE sys.gnDowns
      gla_dials == GnCutDials(sys.gnEx, gla_lk, closer, gla_told, gla_downs) \cup GnThirdDials(sys.gnEx, gla_lk)
  IN [GnBreak(gla_lk) EXCEPT !.conn = conns,
                !.gnDowns = gla_downs,
                !.gnRemoving = {d \in @ : d \notin GnPairs(gla_lk) \/ d \in sys.gnKnown},
                !.gnFresh = @ \ GnPairs(gla_lk),
                !.gnLost = {d \in @ : {d[1], d[2]} # gla_lk \/ d[1] = closer},
                !.gnCuts = {d \in @ : {d[1], d[2]} # gla_lk},
                !.gnEx = GnExCut(@, gla_lk),
                !.connecting = IF gla_dials = {} /\ (GnExLocks(sys.gnEx, gla_lk) \/ GnLateDials(gla_lk)) THEN @ \cup {gla_lk} ELSE @,
                !.gn_dial = @ \cup gla_dials, !.gn_busy = {gla_b \in @ : {gla_b[1], gla_b[2]} # gla_lk},
                !.gnLate = gla_told,
                !.gn_in = @ \cup GnUntold(sys.gnEx, GnExCut(sys.gnEx, gla_lk)),
                !.gn_quit = @ \ GnPairs(gla_lk), !.gn_ack = @ \ GnPairs(gla_lk), !.gn_cancel = @ \ GnPairs(gla_lk),
                \* (the DOWN of the locker ends its lock on the other node)
                !.gn_held = {IF gla_h.gn_by \in gla_lk THEN [gla_h EXCEPT !.gn_sites = @ \ (gla_lk \ {gla_h.gn_by})] ELSE gla_h :
                               gla_h \in {gla_h \in @ : {gla_h.gn_by, gla_h.gn_him} # gla_lk}},
                !.glCalls = {x \in @ : x.phase = "done" \/ {NodeAt(x.by), x.site} # gla_lk},
                !.nodemon = {x \in @ : {NodeAt(x[1]), x[2]} # gla_lk},
                !.gnWrites = {[w EXCEPT !.todo = {n \in @ : {NodeAt(w.by), n} # gla_lk},
                                         !.held = {n \in @ : {NodeAt(w.by), n} # gla_lk},
                                         !.cut = @ \cup {n \in w.todo : {NodeAt(w.by), n} = gla_lk}] : w \in @},
                !.gn = {IF HeldAcross(e, gla_lk) THEN [e EXCEPT !.gone = TRUE] ELSE e : e \in @},
                !.gl = {IF HeldAcross(e, gla_lk) THEN [e EXCEPT !.gone = TRUE] ELSE e : e \in @}, !.mons = @ \ mons,
                !.doomed = IF sys.gnCuts = {} THEN signals
                           ELSE LET gla_n == CHOOSE n \in gla_lk : TRUE
                                    gla_m == CHOOSE n \in gla_lk : n # gla_n
                                IN Evened(Evened(signals, gla_n, gla_m), gla_m, gla_n)]

\* Only the separate outcomes search with GlaGather may enable this.
GlaPack == FALSE
GlaPackOn == TRUE
\* Only while collecting ends. If every remaining nodedown is quiet,
\* no protocol step can cut a link again. For a live link, a session
\* which is no longer fresh stays so. A known peer stays known unless
\* its nodedown is pending. Neither can use a late in_sync (GnInSync).
\* Keep every DOWN of a name: GnNodedown waits for it, and an exchange
\* may still copy its row. If the program itself cuts a link after
\* packing, Disconnect stops this search and Check repeats it unpacked.
GnPack(s) ==
  IF ~GlaPack \/ s.gnLost # {} \/ s.gnCuts # {} \/ ~(s.gnDowns \subseteq s.gnRemoving)
  THEN s
  ELSE LET gla_needed(d) ==
             LET gla_back == <<d[2], d[1]>>
             IN /\ gla_back \notin s.gnKnown \/ gla_back \in s.gnDowns
                /\ {d[1], d[2]} \notin s.conn \/ gla_back \in s.gnFresh
           pending == {d \in s.gn_in : gla_needed(d)}
       IN IF ~s.gn_packed /\ pending = s.gn_in /\ s.gnRemoving = s.gnDowns THEN s
          ELSE [s EXCEPT !.gn_in = pending, !.gnRemoving = s.gnDowns, !.gn_packed = TRUE]

Disconnect(p, site, mb) ==
  IF ~IsAtom(site) THEN SysBad
  ELSE IF GlaNodes = {} THEN SysOk(TAtom("ignored"), sys, mb)
  ELSE IF site \notin GlaNodes \/ site = NodeAt(p) \/ ~Linked(sys, NodeAt(p), site) THEN SysOk(False, sys, mb)
  ELSE IF GlaPack /\ sys.gn_packed THEN SysUnsup("gn_reopen")
  ELSE SysOk(True, CutLink({NodeAt(p), site}, Nil), mb)

GnStart(op, args) ==
  op = "start" /\
  (IF Len(args) = 5 THEN GlobalName(args[5])
   ELSE IsList(args[3]) /\ \E i \in 1..Len(args[3].l) :
     IsTagged(args[3].l[i], 2, "name") /\ GlobalName(Elem(args[3].l[i], 2)))
GnUse(op, args) ==
  \/ op \in {"gn_register", "gn_replace", "gn_remove", "gn_lookup", "gn_names", "gn_done", "gn_sync",
              "gl_contact", "gl_reply", "gl_set", "gl_del", "gl_available"}
  \/ GnStart(op, args)

\* a process that waits for a node to be down, or up (NodeDown, NodeUp)
NodeWait(p) == Alive(p) /\ "gn" \in DOMAIN frame[p].wait /\ frame[p].wait.gn \in {"node_stop", "node_start"}
NodeOpOk(p, args) == Len(args) = 1 /\ args[1] \in GlaNodes /\ args[1] # NodeAt(p) /\ ~GlaLifecycle

\* register_name, re_register_name, unregister_name of a name that is
\* there: the registrar. (A server started under a global name registers
\* itself, see GlaNaming.)
GnWriter(p, op, args) ==
  \/ op \in {"gn_register", "gn_replace"}
  \/ op = "gn_remove" /\ GnOwner(p, args[1]) # NoProc
GnBusy(p, op, args) ==
  \* sync waits for the nodes the caller's node is connected to (nodes()
  \* when it is called) and has not exchanged names with. A nodedown that
  \* is in the name server's mailbox while the link is there again is
  \* before the nodeup and before the call.
  CASE op = "gn_sync" -> \E m \in GlaNodes : GnUp(NodeAt(p), m) /\
                            (<<NodeAt(p), m>> \in sys.gnDowns \/ <<NodeAt(p), m>> \notin sys.gnKnown \cup sys.gn_quit)
    [] op = "gl_reply" -> \E x \in sys.glCalls : x.by = p /\ x.phase # "done"
    [] op = "gn_done" -> \E w \in sys.gnWrites : w.by = p
    \* GlaPlus.Node.stop/1 and start/1 return when the node is down, or
    \* up: the caller waits for NodeDown, NodeUp
    [] op = "node_stop" -> NodeOpOk(p, args) /\ args[1] \notin sys.down
    [] op = "node_start" -> NodeOpOk(p, args) /\ args[1] \in sys.down
    [] OTHER ->
       \* A registration takes global's lock on the caller's node and on
       \* the nodes its name server lists (trans_all_known). It waits for
       \* another registration and for an exchange of names that has the
       \* lock on one of them, and for nothing else: a connection whose
       \* names have not been exchanged yet does not hold it up, the
       \* exchange waits for the lock like any other. A node of the list
       \* that is not connected is connected first (GnReach; or the name
       \* server handles its nodedown first and no longer lists it), and
       \* that node's name server handles the nodedown of the old
       \* connection before the lock request that came over the new one.
       \* The name server has heard of the end of a process whose name it
       \* holds before a request that was made after that end.
       /\ GnWriter(p, op, args)
       /\ LET gla_n == NodeAt(p)
              sites == GnSites(p)
          IN \/ \E w \in sys.gnWrites : w.held \cap sites # {}
             \/ sys.gnEx.on /\ (sys.gnEx.ga \cup sys.gnEx.gb) \cap sites # {}
             \/ GnLateLocks(sites)
             \/ \E m \in sites \ {gla_n} : ~GnUp(gla_n, m) \/ <<m, gla_n>> \in sys.gnDowns
             \/ \E m \in GlaNodes \ {gla_n} : GnUp(gla_n, m) /\ <<gla_n, m>> \in sys.gnDowns
             \/ GnReachOf(p) # {} /\ ~(GnKnownOf(sys, gla_n) \subseteq sites)
             \* (a name of a node that is lost stays until this node notices)
             \/ \E e \in sys.gn : e.site = gla_n /\ ~e.gone /\ ~Alive(e.pid)

(* erpc: a local worker is started at once. Across a connection it is
   the arrival of the request that starts the worker and installs the
   monitor. The carrier only identifies the destination node. *)
RpcMon(p, q, ref) == [ref |-> ref, by |-> p, of |-> q, obj |-> TPid(q), rpc |-> TRUE]
RpcRequest(p, site, gla_job, mode, mb) ==
  LET ref == <<p, refc[p]>>
      \* (erpc:multicall: {monitor, [{tag, Tag}]}, here {tag, Tag})
      gla_tagged == IsTup(mode, 2) /\ Elem(mode, 1) = TAtom("tag")
      gla_tag == IF gla_tagged THEN Elem(mode, 2) ELSE TAtom("DOWN")
      gla_watch == mode = TAtom("monitor") \/ gla_tagged
      gla_sys == IF gla_tagged THEN [sys EXCEPT !.mtag = @ \cup {<<ref, gla_tag>>}] ELSE sys
      ok(s) == OneRef(SysOk(TRef(p, refc[p]), s, mb))
      base == {q \in Procs \ SpareSet : NodeAt(q) = site}
  IN  IF site = NodeAt(p)
      THEN IF FreeSpares = {} THEN [kind |-> "full"]
           ELSE LET q == FirstSpare
                    s == IF gla_watch THEN [gla_sys EXCEPT !.mons = @ \cup {RpcMon(p, q, ref)}, !.rpcw = @ \cup {q}] ELSE gla_sys
                IN [ok(s) EXCEPT !.born = q, !.bfr = SpawnFrame(gla_job)]
      ELSE IF site \notin GlaNodes \/ Apart(p, site)
      THEN ok(IF gla_watch THEN [gla_sys EXCEPT !.doomed = @ \cup
                  {Signal(p, p, DownMsgT(gla_tag, ref, site, TAtom("noconnection")), "cutdown")}] ELSE gla_sys)
      ELSE IF Cardinality({d \in sys.doomed : d[4] = "erpc"}) >= Cardinality(FreeSpares)
      THEN [kind |-> "full"]
      ELSE IF base = {} THEN SysUnsup(":erpc to a node without a carrier")
      ELSE LET dest == TPid(CHOOSE q \in base : TRUE)
               \* Giving up the monitor changes watch, but the worker still returns by exiting.
               req == [r |-> ref, job |-> gla_job, call |-> gla_watch,
                       watch |-> gla_watch, leader |-> Leader(p)]
           IN ok([Dial(gla_sys, NodeAt(p), site) EXCEPT
                    !.doomed = @ \cup {NamedSignal(sys, p, dest, req, "erpc")}])

\* One lock server decides independently. A caller sharing the
\* requester's id holds its own share until it releases it or dies.
GlDecide(p, id, site, op) ==
  LET res == Elem(id, 1)
      req == Elem(id, 2)
      entry == [site |-> site, res |-> res, req |-> req, pid |-> p, gone |-> FALSE]
      mineGl == {e \in sys.gl : e.site = site /\ e.res = res /\ e.req = req /\ e.pid = p}
      free == ~\E e \in sys.gl : e.site = site /\ e.res = res /\ e.req # req /\ Alive(e.pid)
  IN IF op = TAtom("del") THEN [ok |-> True, locks |-> sys.gl \ mineGl]
     ELSE [ok |-> Bool(free), locks |-> IF free /\ mineGl = {} THEN sys.gl \cup {entry} ELSE sys.gl]

SysCall(p, op, g2, mb, loc) ==
  \* OTP ignores nodeup for name exchange with -connect_all false.
  IF GlaConnectAll /\ op = "node_stop"
  THEN SysUnsup("a node stop with connect_all: true is not modelled")
  ELSE IF ManyNodes /\ ~GlaConnectAll /\ op = "gn_sync" /\ (\E gla_lk \in sys.conn : NodeAt(p) \in gla_lk)
  THEN SysUnsup(":global.sync with connect_all: false and connected peers is not modelled")
  ELSE IF GlaNodes # {} /\ (NodeLost(sys) \/ (~ManyNodes /\ (~GlaAutoConnect \/ GlaInitialLinks # AllLinks))) /\ GnUse(op, g2)
  THEN SysUnsup(IF NodeLost(sys) THEN ":global after a node has stopped is not modelled"
                ELSE IF ~GlaAutoConnect THEN ":global with auto_connect: false is not modelled"
                ELSE ":global on nodes that start without their link is not modelled")
  ELSE IF GlaNodes # {} /\ GnBusy(p, op, g2) THEN [kind |-> "gn_wait"]
  ELSE IF GlaNodes # {} /\ op = "rg_new" THEN
    SysUnsup("distributed Registry is not modelled")
  ELSE IF GlaNodes # {} /\ op \in {"exit", "exit_signal"} /\ IsRef(g2[1]) /\ Remote(p, RefOf(g2[1])[1])
  THEN SysUnsup("Process.exit/2 to an alias of a process of another node is not modelled")
  ELSE CASE op = "disconnect" -> Disconnect(p, g2[1], mb)
    [] op = "node_monitor" -> MonitorNodes(p, g2, mb)
    [] op = "nodes" -> ListNodes(p, g2, mb)
    [] op = "connect" -> IF ~IsAtom(g2[1]) THEN SysBad
                         ELSE IF GlaNodes = {} THEN SysOk(TAtom("ignored"), sys, mb)
                         ELSE IF g2[1] = NodeAt(p) THEN SysOk(True, sys, mb)
                         ELSE IF g2[1] \in sys.down THEN SysOk(False, sys, mb)
                         ELSE IF g2[1] \in GlaNodes THEN SysOk(True, Connect(sys, {NodeAt(p), g2[1]}), mb)
                         ELSE SysOk(False, sys, mb)
    \* erlang:monitor_node(Node, Flag): {nodedown, Node} once, when the
    \* link goes; at once when there is none and none is made
    [] op = "monitor_node" ->
         IF ~IsAtom(g2[1]) \/ ~IsBool(g2[2]) THEN SysBad
         ELSE IF GlaNodes = {} THEN SysRaise(TAtom("error"), TAtom("notalive"))
         ELSE IF g2[1] \notin GlaNodes
         THEN SysUnsup("monitor_node/2 of a node that is not one of the scenario's is not modelled")
         ELSE IF g2[2] = False THEN SysOk(True, [sys EXCEPT !.nodemon = @ \ {<<p, g2[1]>>}], mb)
         ELSE IF WatchingNodes(p)
         THEN SysUnsup("net_kernel:monitor_nodes/1 and monitor_node/2 in one process are not modelled")
         ELSE IF <<p, g2[1]>> \in sys.nodemon
         THEN SysUnsup("a second monitor_node(Node, true) of one process is not modelled")
         ELSE IF g2[1] = NodeAt(p) THEN SysOk(True, sys, mb)
         ELSE IF Apart(p, g2[1])
         THEN SysOk(True, [sys EXCEPT !.doomed = @ \cup {Signal(p, p, Info(TTup(<<TAtom("nodedown"), g2[1]>>)), "mail")}], mb)
         ELSE SysOk(True, [Dial(sys, NodeAt(p), g2[1]) EXCEPT !.nodemon = @ \cup {<<p, g2[1]>>}], mb)
    \* GlaPlus.Node.stop(Node), start(Node), by a process of another node:
    \* the call was held until the node was down, or up (GnBusy)
    [] op \in {"node_stop", "node_start"} ->
         IF Len(g2) # 1 \/ g2[1] \notin GlaNodes
         THEN SysUnsup("GlaPlus.Node.stop/1 and start/1 take one of the nodes of the scenario's nodes:")
         ELSE IF g2[1] = NodeAt(p)
         THEN SysUnsup("a process that stops or starts its own node is not modelled")
         ELSE IF GlaLifecycle THEN SysUnsup("a node that stops, with lifecycle, is not modelled")
         ELSE SysOk(TAtom("ok"), sys, mb)
    [] op = "group_leader" -> SysOk(Leader(p), sys, mb)
    [] op = "set_group_leader" ->       \* group_leader(Leader, Pid)
         IF ~IsPid(g2[1]) \/ ~IsPid(g2[2]) \/ IsIoLeader(g2[2]) THEN SysBad
         ELSE IF ~Alive(PidOf(g2[2])) THEN SysBad
         ELSE SysOk(True, WithLeader(sys, PidOf(g2[2]), g2[1], NodeAt(PidOf(g2[2]))), mb)
    [] /\ op \in {"link", "unlink", "monitor", "exit", "exit_signal", "alive", "gla_info_name", "send_after", "start_timer"}
       /\ \E i \in 1..Len(g2) : IsIoLeader(g2[i]) ->
         SysUnsup("the group leader the run starts with is not a process of the model: it can only be read and given to group_leader/2")
    [] op = "flag" ->          \* process_flag(flag, value)
         IF g2[1] # TAtom("trap_exit")
         THEN SysUnsup("process_flag/2 with a flag other than :trap_exit is not modelled")
         ELSE IF ~IsBool(g2[2]) THEN SysBad
         ELSE SysOk(Bool(p \in sys.trap),
                    [sys EXCEPT !.trap = IF g2[2] = True THEN @ \cup {p} ELSE @ \ {p}], mb)
    [] op = "link" ->
         IF ~IsPid(g2[1]) THEN SysBad
         ELSE LET q == PidOf(g2[1])
              IN  IF q = p THEN SysOk(True, sys, mb)
                  \* link_opt checks for a missing local process before looking up the link.
                  ELSE IF ~Remote(p, q) /\ ~Alive(q) /\ p \notin sys.trap THEN SysRaise(TAtom("error"), TAtom("noproc"))
                  ELSE IF Remote(p, q) \/ GlaAsyncSignals
                  THEN LET half(s) == [s EXCEPT !.flk = @ \cup {<<p, q>>}]
                       IN IF <<p, q>> \in sys.flk \/ {p, q} \in sys.links THEN SysOk(True, sys, mb)
                          \* Even when every request arrives, noproc can pile up on the way back.
                          ELSE IF ~Alive(q) /\ Cardinality({d \in Between(q, p) : d[4] = "farexit"}) > MaxMailbox
                          THEN [SysOk(True, sys, mb) EXCEPT !.over = <<p>>]
                          ELSE IF Remote(p, q)
                          THEN IF Apart(p, NodeAt(q))
                               THEN SysOk(True, [half(sys) EXCEPT !.doomed = @ \cup {Signal(q, p, TAtom("noconnection"), "cutexit")}], mb)
                               ELSE LinkRequest(p, q, half(Dial(sys, NodeAt(p), NodeAt(q))), mb, "linkreq")
                          ELSE IF Alive(q) THEN LinkRequest(p, q, half(sys), mb, "linkreq")
                          ELSE SysOk(True, [half(sys) EXCEPT !.doomed = @ \cup {Signal(q, p, TAtom("noproc"), "farexit")}], mb)
                  ELSE IF ~Alive(q) THEN SysEnq(True, sys, mb, p, ExitMsg(q, TAtom("noproc")))
                  ELSE SysOk(True, [sys EXCEPT !.links = @ \cup {{p, q}}], mb)
    [] op = "unlink" ->
         IF ~IsPid(g2[1]) THEN SysBad
         ELSE LET q == PidOf(g2[1])
                  drop == [sys EXCEPT !.flk = @ \ {<<p, q>>}]
              IN IF <<p, q>> \in sys.flk
                 THEN IF IsCut(p, q)
                      THEN SysOk(True, [drop EXCEPT !.doomed = {d \in @ : ~CutHalf(d, p, q)}], mb)
                      ELSE LinkRequest(p, q, drop, mb, "unlinkreq")
                 \* A pair created together (spawn_link) leaves q its half until delivery.
                 ELSE IF GlaAsyncSignals /\ {p, q} \in sys.links
                 THEN LinkRequest(p, q, [sys EXCEPT !.links = @ \ {{p, q}}, !.flk = @ \cup {<<q, p>>}], mb, "unlinkreq")
                 ELSE SysOk(True, [sys EXCEPT !.links = @ \ {{p, q}},
                                               !.doomed = {d \in @ : ~(d[1] = p /\ d[3] = q /\ d[4] = "link")}], mb)
    [] op = "monitor" ->         \* monitor(:process, pid | name) or (..., [alias: mode])
         IF g2[1] # TAtom("process") \/ (~IsPid(g2[2]) /\ ~IsAtom(LocalName(g2[2])) /\ (GlaNodes = {} \/ ~GlaNowhere(g2[2]))) THEN SysBad
         ELSE IF Len(g2) = 3 /\ g2[3] \notin {Nil, AliasOpt("demonitor"), AliasOpt("explicit_unalias")} /\ ~TagOpt(g2[3])
         THEN SysUnsup("monitor/3 with options other than [alias: :demonitor], [alias: :explicit_unalias] and [tag: term] is not modelled")
         ELSE LET q   == ResAt(p, g2[2])
                  ref == <<p, refc[p]>>
                  obj == IF IsAtom(g2[2]) THEN TTup(<<g2[2], NodeAt(p)>>) ELSE g2[2]
                  self == q = p     \* no monitoring of oneself: a reference and nothing else
                  \* the reference is an alias of the caller too; with
                  \* :demonitor it is one for as long as the monitor is there
                  gla_tagged == Len(g2) = 3 /\ TagOpt(g2[3])
                  gla_tag == IF gla_tagged THEN Elem(g2[3].l[1], 2) ELSE TAtom("DOWN")
                  mode == IF Len(g2) = 3 /\ g2[3] # Nil /\ ~gla_tagged THEN Elem(g2[3].l[1], 2).a ELSE "none"
                  dead == q = NoProc \/ ~Alive(q)
                  als  == IF mode \in {"explicit_unalias", "demonitor"}
                          THEN {[ref |-> ref, mode |-> mode]} ELSE {}
                  sysA == [Dial(sys, NodeAt(p), AddrNode(p, g2[2])) EXCEPT !.als = @ \cup als,
                             !.mtag = IF gla_tagged THEN @ \cup {<<ref, gla_tag>>} ELSE @]
                  \* no link to its node and none is made: noconnection
                  gla_apart == GlaNowhere(g2[2]) \/ (RemoteAddress(p, g2[2]) /\ Apart(p, AddrNode(p, g2[2])))
                  \* (of a process that is gone: the monitor is there until
                  \* its DOWN message arrives, which is later, see LateDown)
              IN  IF self THEN OneRef(SysOk(TRef(p, refc[p]), sys, mb))
                  ELSE IF gla_apart
                  THEN OneRef(SysOk(TRef(p, refc[p]),
                                    [sysA EXCEPT !.doomed = @ \cup
                                       {<<p, DownMsgT(gla_tag, ref, obj, TAtom("noconnection")), p, "cutdown", SignalPos(p, p)>>}], mb))
                  \* a name of another node: the request is on its way, and
                  \* that node looks the name up when it arrives (ReapNamed)
                  \* (and a pid of another node: that node finds the process
                  \* when the request arrives, or says noproc)
                  ELSE IF (FarName(p, g2[2]) \/ FarPid(p, g2[2])) /\ NameCarrier(sys, p, g2[2]) # NoProc
                  THEN OneRef(SysOk(TRef(p, refc[p]),
                                    [sysA EXCEPT !.doomed = @ \cup
                                       {NamedSignal(sys, p, g2[2], TRef(p, refc[p]), "monitor")}], mb))
                  ELSE
                  OneRef(SysOk(TRef(p, refc[p]),
                               [sysA EXCEPT !.doomed = IF GlaAsyncSignals /\ ~dead THEN
                                  @ \cup {Signal(p, q, TRef(p, refc[p]), "monitor")} ELSE @,
                                !.mons = @ \cup
                                  {[ref |-> ref, by |-> p, of |-> IF dead THEN NoProc ELSE q,
                                    obj |-> obj]}], mb))
    [] op = "alias" ->           \* alias(): a reference that messages can be sent to
         IF Len(g2) = 1 /\ g2[1] \notin {Nil, TList(<<TAtom("explicit_unalias")>>)}
         THEN SysUnsup("alias/1 with options other than [:explicit_unalias] is not modelled")
         ELSE OneRef(SysOk(TRef(p, refc[p]),
                           [sys EXCEPT !.als = @ \cup {[ref |-> <<p, refc[p]>>,
                                                        mode |-> "explicit_unalias"]}], mb))
    [] op = "unalias" ->
         IF ~IsRef(g2[1]) THEN SysBad
         ELSE SysOk(Bool(\E a \in sys.als : a.ref = RefOf(g2[1]) /\ a.ref[1] = p),
                    [sys EXCEPT !.als = {a \in @ : a.ref # RefOf(g2[1]) \/ a.ref[1] # p}], mb)
    [] op = "demonitor" ->       \* demonitor(ref) or demonitor(ref, [:flush])
         \* (a reference that another node made is a badarg)
         IF ~IsRef(g2[1]) \/ Remote(p, RefOf(g2[1])[1]) THEN SysBad
         ELSE IF Len(g2) = 2 /\ ~(IsList(g2[2]) /\ \A i \in 1..Len(g2[2].l) :
                                       g2[2].l[i] \in {TAtom("flush"), TAtom("info")})
         THEN SysUnsup("demonitor/2 with options other than :flush and :info is not modelled")
         \* (with :info: whether the monitor was there to be removed)
         ELSE IF Len(g2) = 2 /\ \E i \in 1..Len(g2[2].l) : g2[2].l[i] = TAtom("info")
         THEN SysOk(Bool(GlaMonInfo(p, g2[1])),
                    [sys EXCEPT !.mons = {m \in @ : m.ref # RefOf(g2[1]) \/ m.by # p},
                                !.doomed = IF RefOf(g2[1])[1] = p THEN DropDown(DropMon(@, RefOf(g2[1])), p, g2[1]) ELSE @,
                                !.als  = {a \in @ : a.ref # RefOf(g2[1]) \/ a.ref[1] # p
                                                     \/ a.mode # "demonitor"}],
                    IF \E i \in 1..Len(g2[2].l) : g2[2].l[i] = TAtom("flush")
                    THEN [mb EXCEPT ![p] = GlaFlushed(@, p, g2[1])]
                    ELSE mb)
         \* (the monitor of another process stays: only who monitors can
         \* take a monitor away)
         ELSE SysOk(True, [sys EXCEPT !.mons = {m \in @ : m.ref # RefOf(g2[1]) \/ m.by # p},
                                      !.doomed = IF RefOf(g2[1])[1] = p THEN DropDown(DropMon(@, RefOf(g2[1])), p, g2[1]) ELSE @,
                                      !.als  = {a \in @ : a.ref # RefOf(g2[1]) \/ a.ref[1] # p
                                                           \/ a.mode # "demonitor"}],
                    IF Len(g2) = 2 /\ g2[2] # Nil
                    THEN [mb EXCEPT ![p] = GlaFlushed(@, p, g2[1])]
                    ELSE mb)
    \* a request made with send_request: its replies carry [alias | Ref]
    [] op = "alias_tag" ->
         IF ~IsRef(g2[1]) THEN SysBad
         ELSE SysOk(TAtom("ok"), [sys EXCEPT !.atag = @ \cup {RefOf(g2[1])}], mb)
    \* a request that is given up (gen:receive_response after its timeout):
    \* the monitor goes, with its DOWN if that has arrived, and with it the
    \* alias: a reply that is sent from now on is dropped. One step, as
    \* demonitor is on the BEAM. Only the process that made the request.
    \* (a stop, which is not in sys.atag, takes its answer {Ref, ok} away too)
    [] op = "give_up_request" ->
         IF ~IsRef(g2[1]) THEN SysBad
         ELSE IF RefOf(g2[1])[1] # p
         THEN SysUnsup("receive_response/2 by a process that did not make the request")
         ELSE SysOk(TAtom("ok"),
                    [sys EXCEPT !.late = @ \cup {RefOf(g2[1])},
                                !.als = {a \in @ : a.ref # RefOf(g2[1])},
                                !.doomed = DropDown(DropMon(IF ~GlaMailTravels \/ RefOf(g2[1]) \in sys.atag THEN @ ELSE
                                  {d \in @ : ~(d[1] = p /\ d[4] = "mail" /\ d[2].k = "info" /\ d[2].msg = TTup(<<g2[1], TAtom("ok")>>))},
                                  RefOf(g2[1])), p, g2[1]),
                                !.mons = {m \in @ : m.ref # RefOf(g2[1]) \/ m.by # p}],
                    [mb EXCEPT ![p] = SelectSeq(@, LAMBDA m : ~IsDownFor(m, g2[1])
                      /\ (RefOf(g2[1]) \in sys.atag \/ ~(m.k = "info" /\ m.msg = TTup(<<g2[1], TAtom("ok")>>))))])
    [] op = "make_ref" -> OneRef(SysOk(TRef(p, refc[p]), sys, mb))
    [] op \in {"send_after", "start_timer"} ->    \* (time, dest, msg) or (time, dest, msg, opts)
         IF ~IsInt(g2[1]) \/ (~IsPid(g2[2]) /\ ~IsAtom(g2[2])) \/ ~TimerOptsOk(g2) THEN SysBad
         ELSE IF IsPid(g2[2]) /\ Remote(p, PidOf(g2[2])) THEN SysBad
         ELSE IF g2[1].i < 0 /\ ~TimerAbs(g2) THEN SysBad
         ELSE IF IsPid(g2[2]) /\ ~Alive(PidOf(g2[2])) THEN OneRef(SysOk(TRef(p, refc[p]), sys, mb))
         ELSE LET msg == IF op = "start_timer"
                         THEN TTup(<<TAtom("timeout"), TRef(p, refc[p]), g2[3]>>) ELSE g2[3]
              IN  OneRef(SysOk(TRef(p, refc[p]),
                               [sys EXCEPT !.timers = @ \cup
                                  {[ref |-> <<p, refc[p]>>, to |-> g2[2], msg |-> msg,
                                    time |-> g2[1], ev |-> NoneT, nm |-> NoneT, gone |-> FALSE,
                                    at |-> IF TimerAbs(g2) THEN g2[1].i ELSE sys.now + g2[1].i,
                                    ack |-> NoProc, kind |-> loc, done |-> FALSE,
                                    fly |-> FALSE]}], mb))
    [] op = "read_timer" ->      \* the time left, or false
         IF ~IsRef(g2[1]) THEN SysBad
         ELSE LET hit == {t \in sys.timers : t.ref = RefOf(g2[1]) /\ ~Remote(p, t.ref[1]) /\ ~t.gone /\ ~t.done /\ ~t.fly /\ TimerHas(t)}
              IN  IF hit = {} THEN SysOk(False, sys, mb)
                  ELSE SysOk(TimeLeft(CHOOSE t \in hit : TRUE), sys, mb)
    [] op = "cancel_timer" ->
         IF ~IsRef(g2[1]) THEN SysBad
         ELSE IF Len(g2) = 2 /\ (~IsList(g2[2]) \/ \E i \in 1..Len(g2[2].l) :
                      ~(IsTup(g2[2].l[i], 2) /\ Elem(g2[2].l[i], 1) \in {TAtom("info"), TAtom("async")}
                        /\ IsBool(Elem(g2[2].l[i], 2)))) THEN SysBad
         ELSE \* (a timer is its node's: of another node's reference it is false)
              LET all == {t \in sys.timers : t.ref = RefOf(g2[1]) /\ ~Remote(p, t.ref[1]) /\ ~t.fly /\ ~t.gone /\ ~t.done}
                  hit == {t \in all : TimerHas(t)}
                  sys0 == [sys EXCEPT !.timers = @ \ (all \ hit)]
                  opts == IF Len(g2) = 2 THEN g2[2].l ELSE <<>>
                  gla_flag(k, default) == LET hits == {i \in 1..Len(opts) : Elem(opts[i], 1) = TAtom(k)}
                                      IN IF hits = {} THEN default
                                         ELSE Elem(opts[CHOOSE i \in hits : \A j \in hits : j <= i], 2) = True
                  quiet == ~gla_flag("info", TRUE)
                  async == gla_flag("async", FALSE)
                  \* ... and with info (the default) the outcome comes later, as
                  \* the message {cancel_timer, Ref, TimeLeft | false}
                  marked == {[t EXCEPT !.gone = TRUE, !.ack = IF quiet THEN NoProc ELSE p] : t \in hit}
                  nack   == Info(TTup(<<TAtom("cancel_timer"), g2[1], False>>))
              IN  IF async /\ ~quiet /\ hit = {}
                  THEN SysEnq(TAtom("ok"), sys0, mb, p, nack)
                  ELSE IF async
                  THEN SysOk(TAtom("ok"), [sys0 EXCEPT !.timers = (@ \ hit) \cup marked], mb)
                  ELSE IF quiet /\ ~Remote(p, RefOf(g2[1])[1]) THEN SysOk(TAtom("ok"), [sys0 EXCEPT !.timers = @ \ hit], mb)
                  ELSE IF hit = {} THEN SysOk(False, sys0, mb)
                  ELSE SysOk(TimeLeft(CHOOSE t \in hit : TRUE),
                             [sys0 EXCEPT !.timers = @ \ hit], mb)
    [] op \in {"exit", "exit_signal"} ->
         IF ~IsPid(g2[1]) /\ ~(IsRef(g2[1]) /\ Len(g2) = 2) THEN SysBad
         ELSE LET q == IF IsPid(g2[1]) THEN PidOf(g2[1]) ELSE AliasOf(RefOf(g2[1]))
                  reason == g2[2]
              \* (to another node: a signal among those of p to q, in both
              \* modes. It makes the link between the nodes as a message does,
              \* and nothing comes of it without one, or for a process that
              \* is gone.)
                  \* (the process an alias is of, whether or not it is still one:
                  \* the signal goes out and makes the link)
                  gla_owner == IF IsPid(g2[1]) THEN q ELSE RefOf(g2[1])[1]
              IN IF gla_owner \in Procs /\ Remote(p, gla_owner)
                 THEN SysOk(True, IF Apart(p, NodeAt(gla_owner)) THEN sys
                                  ELSE [Dial(sys, NodeAt(p), NodeAt(gla_owner)) EXCEPT !.doomed =
                                          IF q # NoProc /\ Alive(q) THEN @ \cup {Signal(p, q, reason, "exit")} ELSE @], mb)
                 ELSE IF q = NoProc \/ ~Alive(q) THEN SysOk(True, sys, mb)
                 \* erlang:exit_signal/2 returns, and the process handles the signal
                 \* when it next handles signals: in a GenServer or a gen_statem that
                 \* can be between two things the model does in one step (the reply
                 \* of {stop, Reason, Reply, State} and the exit: on the BEAM the
                 \* caller can have the reply and a monitor read killed).
                 ELSE IF op = "exit_signal" /\ q = p /\ (IsServer(p) \/ IsStatem(p))
                 THEN SysUnsup("an asynchronous exit signal of a GenServer or a gen_statem to itself (erlang:exit_signal/2, which Elixir 1.21 compiles Process.exit/2 to): it can take effect between the reply and the exit of one step. Use exit/1, or :erlang.exit(self(), reason)")
                 ELSE IF op = "exit" /\ q = p /\ IsPid(g2[1])
                 THEN (IF reason # TAtom("kill") /\ p \in sys.trap THEN SysEnq(True, sys, mb, p, ExitMsg(p, reason))
                       ELSE SysExit(IF reason = TAtom("kill") THEN TAtom("killed") ELSE reason))
                 ELSE SysOk(True, [sys EXCEPT !.doomed = @ \cup {Signal(p, q, reason, "exit")}], mb)
    \* whereis/1 (g2[2]: what "nobody" reads as) and GenServer.whereis/1
    [] op = "whereis_a" ->
         IF ~IsAtom(g2[1]) THEN SysBad
         ELSE SysOk(IF NameTaken(p, g2[1]) THEN TPid(ResAt(p, g2[1])) ELSE g2[2], sys, mb)
    [] op = "whereis_g" ->
         IF IsPid(g2[1]) THEN SysOk(g2[1], sys, mb)
         ELSE IF ~GlaServerRef(g2[1]) THEN SysRaise(TAtom("error"), TAtom("function_clause"))
         ELSE IF IsTup(g2[1], 2) /\ Elem(g2[1], 1) # TAtom("global") /\ (RemoteAddress(p, g2[1]) \/ GlaNowhere(g2[1]))
         THEN SysOk(g2[1], sys, mb)
         ELSE IF GlobalName(g2[1]) THEN LET q == ServerAt(p, g2[1]) IN SysOk(IF q = NoProc THEN TAtom("nil") ELSE TPid(q), sys, mb)
         ELSE IF GlaViaOther(g2[1]) THEN SysUnsup(GlaViaText(g2[1], "whereis_name/1", "a lookup"))
         ELSE IF ViaBad(g2[1], RgkView, {x \in Procs : Alive(x)}) THEN SysBad
         ELSE SysOk(IF NameTaken(p, g2[1]) THEN TPid(ResAt(p, g2[1])) ELSE TAtom("nil"), sys, mb)
    [] op = "alive" ->
         IF ~IsPid(g2[1]) THEN SysBad ELSE IF Remote(p, PidOf(g2[1])) THEN SysBad ELSE SysOk(Bool(Alive(PidOf(g2[1]))), sys, mb)
    \* process_info(Pid, registered_name): one request, answered by that
    \* process (g2[2], g2[3]: see InfoRegName, which code reads with where
    \* there can be no step)
    [] op = "gla_info_name" ->
         IF ~IsPid(g2[1]) THEN SysBad
         ELSE LET q   == PidOf(g2[1])
                  dyn == {e \in sys.reg : e[2] = q}
                  tag(n) == TTup(<<TAtom("registered_name"), n>>)
              IN  IF Remote(p, q) THEN SysBad
                  ELSE SysOk(IF ~Alive(q) THEN g2[2]
                             ELSE IF dyn # {} THEN tag((CHOOSE e \in dyn : TRUE)[1])
                             ELSE IF StaticName(q) # Nil THEN tag(StaticName(q)) ELSE g2[3], sys, mb)
    \* process_info(self(), links): see InfoLinks
    [] op = "gla_info_links" ->
         IF ~IsPid(g2[1]) THEN SysBad
         ELSE IF PidOf(g2[1]) # p THEN SysUnsup("process_info(pid, :links) or (pid, :trap_exit) of a process other than the caller")
         ELSE SysOk(TTup(<<TAtom("links"), TList(PidSeq(LinkedTo(p)))>>), sys, mb)
    [] op = "erpc" ->
         IF g2[3] = TAtom("spawn") /\ (GlaHalts \/ GlaCuts \/ GlaConnectAll \/ g2[1] \notin GlaNodes \/ Apart(p, g2[1]))
         THEN SysUnsup("Node.spawn requires a stable connection")
         ELSE RpcRequest(p, g2[1], g2[2], g2[3], mb)
    [] op = "spawn" ->           \* spawn(fun), spawn_link(fun), spawn_monitor(fun)
         LET free == FreeSpares
         IN  IF ~IsFun(g2[1]) THEN SysBad
             \* (spawn_monitor/1 wants a function of no arguments; spawn/1 and
             \* spawn_link/1 take any function, and the new process ends
             \* with badarity)
             \* (from OTP 29 on spawn_link/1 wants one too: "strict"; with
             \* spawn_opt/2 a monitor takes any function: "lax")
             ELSE IF g2[1].f[2] # 0 /\ ((g2[2] = TAtom("monitor") /\ g2[Len(g2)] # TAtom("lax")) \/ (Len(g2) = 3 /\ g2[3] = TAtom("strict")))
             THEN SysBad
             ELSE IF free = {} THEN [kind |-> "full"]
             ELSE LET q == FirstSpare
                      born(r) == [r EXCEPT !.born = q, !.bfr = SpawnFrame(g2[1])]
                  IN  CASE g2[2] = TAtom("link") ->
                             born(SysOk(TPid(q), [sys EXCEPT !.links = @ \cup {{p, q}}], mb))
                        [] g2[2] = TAtom("monitor") ->
                             born(OneRef(SysOk(TTup(<<TPid(q), TRef(p, refc[p])>>),
                                               [sys EXCEPT !.mons = @ \cup
                                                  {[ref |-> <<p, refc[p]>>, by |-> p, of |-> q,
                                                    obj |-> TPid(q)]}], mb)))
                        [] g2[2] = TAtom("link_monitor") ->   \* spawn_opt(fun, [link, monitor])
                             born(OneRef(SysOk(TTup(<<TPid(q), TRef(p, refc[p])>>),
                                               [sys EXCEPT !.links = @ \cup {{p, q}},
                                                           !.mons = @ \cup
                                                  {[ref |-> <<p, refc[p]>>, by |-> p, of |-> q,
                                                    obj |-> TPid(q)]}], mb)))
                        \* {monitor, [{tag, Tag}]}: {tag, Tag}, or {tag, Tag, link}
                        \* (spawn_opt/2 takes a function of any arity)
                        [] IsTup(g2[2], 2) \/ IsTup(g2[2], 3) ->
                             born(OneRef(SysOk(TTup(<<TPid(q), TRef(p, refc[p])>>),
                                               [sys EXCEPT !.links = IF IsTup(g2[2], 3) THEN @ \cup {{p, q}} ELSE @,
                                                           !.mtag = @ \cup {<<<<p, refc[p]>>, Elem(g2[2], 2)>>},
                                                           !.mons = @ \cup
                                                  {[ref |-> <<p, refc[p]>>, by |-> p, of |-> q,
                                                    obj |-> TPid(q)]}], mb)))
                        [] OTHER -> born(SysOk(TPid(q), sys, mb))
    [] op \in {"register", "pg_new"} ->        \* register(Name, Pid)
         IF ~IsAtom(g2[1]) \/ ~IsPid(g2[2]) \/ g2[1] = TAtom("undefined") THEN SysBad
         ELSE LET q == PidOf(g2[2])
              IN  IF Remote(p, q) \/ ~Alive(q) \/ NameTaken(p, g2[1]) \/ (\E e \in sys.reg : e[2] = q)
                     \/ StaticName(q) # Nil
                  THEN SysBad
                  ELSE LET gla_named == Named(sys, g2[1], q, p)
                       IN SysOk(True, IF op = "pg_new" THEN [gla_named EXCEPT !.pgs = @ \cup {<<g2[1], q>>}] ELSE gla_named, mb)
    [] op = "unregister" ->
         IF ~IsAtom(g2[1]) \/ ~NameTaken(p, g2[1]) THEN SysBad
         ELSE IF ~(\E e \in sys.reg : e[1] = g2[1] /\ Alive(e[2]) /\ NodeAt(e[2]) = NodeAt(p))
         THEN SysUnsup("unregister of a name the scenario gave is not modelled")
         ELSE SysOk(True, [sys EXCEPT !.reg = {e \in @ : e[1] # g2[1] \/ NodeAt(e[2]) # NodeAt(p)}], mb)
    [] op = "start" ->           \* GenServer.start_link(Module, Arg, Opts), GenServer.start
         \* Only {local, Name} loses its tag. Keep the registry and key together.
         LET opts  == IF IsList(g2[3]) THEN g2[3].l ELSE <<>>
             \* (of several names, times and spawn_opts the first counts)
             gla_name == GlaFirstOpt(opts, "name")
             nm    == IF Len(g2) = 5 THEN (IF IsTagged(g2[5], 2, "local") THEN Elem(g2[5], 2) ELSE g2[5])
                      ELSE IF gla_name = 0 THEN NoneT
                      \* (name: nil is no name: GenServer drops it)
                      ELSE IF Elem(opts[gla_name], 2) = TAtom("nil") THEN NoneT
                      ELSE Elem(opts[gla_name], 2)
             gla_time == GlaFirstOpt(opts, "timeout")
             tmo   == IF gla_time = 0 THEN NoneT
                      ELSE IF Elem(opts[gla_time], 2) = TAtom("infinity") THEN NoneT
                      ELSE Elem(opts[gla_time], 2)
             gla_linked == g2[4] = TAtom("link")
             gla_stop == GlaStartOpts(opts, Len(g2) = 4, gla_linked, GlaMailTravels)
         IN
         IF ~IsAtom(g2[1]) THEN SysBad
         ELSE IF g2[1] \notin StartMods \cup StartSmMods
         THEN SysUnsup("GenServer.start of a module that is not a GenServer or gen_statem module of the scenario")
         \* gen looks for timeout, spawn_opt, debug and hibernate_after with
         \* lists:keyfind/3 and passes over everything else, a name in the
         \* options of :gen_server too (GlaNoNames). GenServer looks for name,
         \* and then takes a list of pairs only.
         ELSE IF ~IsList(g2[3]) THEN SysUnsup("GenServer.start with options that are not a list")
         ELSE IF gla_stop # "" THEN SysUnsup(gla_stop)
         ELSE IF tmo # NoneT /\ ~(IsInt(tmo) /\ tmo.i >= 0)
         THEN SysUnsup("GenServer.start with a timeout that is neither a time nor infinity")
         \* (nobody can have it: {error, {already_started, undefined}})
         ELSE IF nm = TAtom("undefined") THEN SysUnsup("GenServer.start with the name :undefined is not modelled")
         ELSE IF GlaViaOther(nm) THEN SysUnsup(GlaViaText(nm, "whereis_name/1", "a start"))
         ELSE IF Len(g2) = 5 /\ ~IsTagged(g2[5], 2, "local") /\ ~GlobalName(g2[5]) /\ ~ViaReg(g2[5]) /\ ~GlaViaName(g2[5])
         THEN SysUnsup("gen_server:start_link/4 with a name other than {local, Name}, {global, Name} or {:via, Registry, _} is not modelled")
         ELSE IF nm # NoneT /\ ~IsAtom(nm) /\ ~ViaReg(nm) /\ ~GlobalName(nm) /\ ~GlaViaName(nm)
         THEN SysUnsup("GenServer.start with a name other than an atom, {:global, _} or {:via, Registry, _} is not modelled")
         ELSE IF ViaReg(nm) /\ ~\E e \in RgkView : e.name = Elem(Elem(nm, 3), 1) /\ e.kind = TAtom("unique")
         THEN SysUnsup("a {:via, Registry, _} name for a registry that is not started, or is not unique")
         \* the name is taken: no process is left behind
         ELSE IF nm # NoneT /\ ServerAt(p, nm) # NoProc /\ (GlobalName(nm) \/ Alive(ServerAt(p, nm)))
         THEN SysOk(TTup(<<TAtom("error"), TTup(<<TAtom("already_started"), TPid(ServerAt(p, nm))>>)>>),
                    sys, mb)
         \* (after the look for the name: gen:start/6)
         ELSE IF GlaSpawnBad(opts, gla_linked, GlaMailTravels) THEN SysBad
         ELSE IF FreeSpares = {} THEN [kind |-> "full"]
         ELSE LET q == FirstSpare
                  sysA == [sys EXCEPT !.dyn[q] = g2[1],
                                    !.par[q] = IF g2[4] = TAtom("link") THEN p ELSE "noproc",
                                    !.links = IF g2[4] = TAtom("link") THEN @ \cup {{p, q}} ELSE @]
                  \* (registered before init/1 runs)
                  via  == Elem(nm, 3)
                  \* (registry: :source -- what Registry.register_name/2 does in
                  \* the new process: a link to the partition, a row in its
                  \* table of pids, the row of the key)
                  srck == CHOOSE e \in RgkView : e.name = Elem(via, 1)
                  sysB == IF nm = NoneT THEN sysA
                          ELSE IF ViaReg(nm) /\ GlaRegistrySource
                          THEN [sysA EXCEPT !.links = @ \cup {{q, srck.owner}}, !.uniq[NodeAt(p)] = @ + 1]
                          ELSE IF ViaReg(nm)
                          THEN LET k == CHOOSE e \in sys.rgk : e.name = Elem(via, 1)
                               IN  [sysA EXCEPT
                                      !.rgp = @ \cup {RgPidRow(@, Elem(via, 1), Elem(via, 2), q, k.owner)},
                                      !.rg = @ \cup {[reg |-> Elem(via, 1), key |-> Elem(via, 2), pid |-> q,
                                                      val |-> IF Len(via.t) = 3 THEN Elem(via, 3)
                                                              ELSE TAtom("nil"),
                                                      owner |-> k.owner, n |-> RgNext(Elem(via, 1))]},
                                      !.links = @ \cup {{q, k.owner}}]
                          \* (with nodes the new process registers itself, step by step)
                          ELSE IF (GlobalName(nm) /\ GlaNodes # {}) \/ GlaViaName(nm) THEN sysA
                          ELSE IF GlobalName(nm) THEN GnWrite(sysA, p, Elem(nm, 2), q, GnDefault)
                          ELSE Named(sysA, nm, q, p)
              \* (val: the time the start waits for init/1, or none)
              IN  [OneRef(SysOk(tmo, sysB, mb)) EXCEPT
                     !.ins = IF nm # NoneT /\ ViaReg(nm) /\ GlaRegistrySource
                             THEN <<<<srck.pids, TTup(<<TPid(q), Elem(via, 2), srck.keys, TInt(sys.uniq[NodeAt(p)] + 1)>>)>>,
                                    <<srck.keys,
                                      TTup(<<Elem(via, 2),
                                             TTup(<<TPid(q), IF Len(via.t) = 3 THEN Elem(via, 3)
                                                             ELSE TAtom("nil")>>)>>)>>>>
                             ELSE <<>>,
                     !.born = q, !.hold = TRUE,
                     !.bfr = [pc |-> IF GlobalName(nm) /\ GlaNodes # {} THEN "gla_naming"
                                     ELSE IF GlaViaName(nm) THEN "gla_via" ELSE "gla_started",
                              env |-> IF GlaViaName(nm) THEN [m |-> g2[1], a |-> g2[2], v |-> Elem(nm, 2), n |-> Elem(nm, 3),
                                                              s |-> Bool(g2[1] \in StartSmMods)]
                                      ELSE IF GlobalName(nm) /\ GlaNodes # {} THEN [m |-> g2[1], a |-> g2[2], n |-> Elem(nm, 2)]
                                      ELSE [m |-> g2[1], a |-> g2[2]],
                              wait |-> [w |-> FALSE],
                              ctx |-> [k |-> IF g2[1] \in StartSmMods THEN "sminit" ELSE "init",
                                       starter |-> p, sref |-> <<p, refc[p]>>, name |-> nm]]]
    [] op = "pt_put" ->          \* persistent_term:put(Key, Value)
         SysOk(TAtom("ok"), [sys EXCEPT !.pt = {e \in @ : e[1] # <<NodeAt(p), g2[1]>>} \cup {<<<<NodeAt(p), g2[1]>>, g2[2]>>}], mb)
    [] op = "pt_get" ->          \* get(Key), get(Key, Default)
         LET hit == {e \in sys.pt : e[1] = <<NodeAt(p), g2[1]>>}
         IN  IF hit # {} THEN SysOk((CHOOSE e \in hit : TRUE)[2], sys, mb)
             ELSE IF Len(g2) = 2 THEN SysOk(g2[2], sys, mb)
             ELSE SysBad
    [] op = "pt_erase" ->
         SysOk(Bool(\E e \in sys.pt : e[1] = <<NodeAt(p), g2[1]>>),
               [sys EXCEPT !.pt = {e \in @ : e[1] # <<NodeAt(p), g2[1]>>}], mb)
    [] op = "cnt_new" ->         \* counters:new(Size, Opts), atomics:new(Size, Opts)
         IF ~IsInt(g2[1]) \/ g2[1].i < 1 THEN SysBad
         \* (the options: a list of write_concurrency / atomics for counters,
         \* of {signed, boolean} for atomics; unsigned ones wrap around)
         ELSE IF ~IsList(g2[2]) THEN SysBad
         ELSE IF g2[3] = TAtom("counters")
                 /\ \E i \in 1..Len(g2[2].l) :
                      Len(g2[2].l) # 1 \/ g2[2].l[i] \notin {TAtom("write_concurrency"), TAtom("atomics")} THEN SysBad
         ELSE IF g2[3] = TAtom("atomics")
                 /\ \E i \in 1..Len(g2[2].l) :
                      ~(IsTup(g2[2].l[i], 2) /\ Elem(g2[2].l[i], 1) = TAtom("signed")
                        /\ IsBool(Elem(g2[2].l[i], 2))) THEN SysBad
         ELSE IF g2[3] = TAtom("atomics")
                 /\ \E i \in 1..Len(g2[2].l) : Elem(g2[2].l[i], 2) = False
         THEN SysUnsup("atomics:new/2 with signed: false (unsigned 64-bit integers that wrap around) is not modelled")
         ELSE LET gla_backend == IF g2[2].l = <<TAtom("write_concurrency")>> THEN TAtom("write_concurrency")
                             ELSE TAtom("atomics")
                  ref == TRef(p, refc[p])
              IN OneRef(SysOk(IF g2[3] = TAtom("counters") THEN TTup(<<gla_backend, ref>>) ELSE ref,
                              [sys EXCEPT !.cnt = @ \cup {[ref |-> RefOf(ref), backend |-> gla_backend,
                                                          v |-> [i \in 1..g2[1].i |-> 0]]}], mb))
    [] op \in {"cnt", "counter"} ->
         LET gla_handle == g2[2]
             r == IF op = "counter" /\ IsTup(gla_handle, 2) THEN Elem(gla_handle, 2) ELSE gla_handle
             gla_backend == IF op = "cnt" THEN TAtom("atomics")
                        ELSE IF IsTup(gla_handle, 2) THEN Elem(gla_handle, 1) ELSE NoneT
             hit == IF IsRef(r) THEN {c \in sys.cnt : c.ref = RefOf(r) /\ ~Remote(p, c.ref[1]) /\ c.backend = gla_backend} ELSE {}
         IN  IF hit = {} \/ ~IsInt(g2[3]) THEN SysBad
             ELSE LET c  == CHOOSE c \in hit : TRUE
                      i  == g2[3].i
                      old == c.v[i]
                      set(n) == [sys EXCEPT !.cnt = (@ \ {c}) \cup {[c EXCEPT !.v[i] = n]}]
                  IN  IF i < 1 \/ i > Len(c.v) THEN SysBad
                      ELSE IF g2[1] = "get" THEN SysOk(TInt(old), sys, mb)
                      ELSE IF ~IsInt(g2[4]) THEN SysBad
                      ELSE (CASE g2[1] = "put" -> SysOk(TAtom("ok"), set(g2[4].i), mb)
                              [] g2[1] = "add" -> SysOk(TAtom("ok"), set(old + g2[4].i), mb)
                             [] g2[1] = "sub" -> SysOk(TAtom("ok"), set(old - g2[4].i), mb)
                             [] g2[1] = "add_get" -> SysOk(TInt(old + g2[4].i), set(old + g2[4].i), mb)
                             [] g2[1] = "sub_get" -> SysOk(TInt(old - g2[4].i), set(old - g2[4].i), mb)
                             [] g2[1] = "exchange" -> SysOk(TInt(old), set(g2[4].i), mb)
                             [] g2[1] = "cas" ->      \* compare_exchange(Ref, Ix, Expected, Desired)
                                  IF ~IsInt(g2[5]) THEN SysBad
                                  ELSE IF old = g2[4].i THEN SysOk(TAtom("ok"), set(g2[5].i), mb)
                                  ELSE SysOk(TInt(old), sys, mb))
    \* ---- Registry (GlaPlus.Models.Registry) -------------------------------
    [] op = "rg_new" ->          \* (name, keys, owner)
         IF g2[2] \notin {TAtom("unique"), TAtom("duplicate")}
         THEN SysUnsup("Registry.start_link with keys other than :unique and :duplicate is not modelled")
         ELSE SysOk(TAtom("ok"),
                    [sys EXCEPT !.rgk = {e \in @ : e.name # g2[1]} \cup
                                         {[name |-> g2[1], kind |-> g2[2], owner |-> PidOf(g2[3]),
                                           by |-> p]}], mb)
    \* erlang:unique_integer/0,1: 1, 2, 3, ... in the order of the calls
    \* on the caller's node, since that node started. The BEAM's are unique
    \* in one VM and no more: two nodes give the same integers, and a node
    \* that starts again gives again what it gave before (with monotonic:
    \* the same sequence on every VM; without: values that depend on the
    \* schedulers, and negative ones without positive). So an integer of
    \* one node can be equal to one of another node or of the node as it
    \* was, and is not greater because it was made later. Not in the model:
    \* that the integers without monotonic are in no order (here they are
    \* in the order of the calls), the negative ones, and which numbers.
    \* The options: a list of positive and monotonic, anything else is
    \* badarg. Without positive the BEAM's integers begin at the least one
    \* it has and are negative for longer than a run lasts: here they
    \* begin above MinInt (so a comparison with 0 says what it says on the
    \* BEAM, as long as MinInt is negative).
    [] op = "unique_int" ->
         LET gla_opts == IF Len(g2) = 0 THEN TList(<<>>) ELSE g2[1]
             gla_n == sys.uniq[NodeAt(p)] + 1
         IN IF ~IsList(gla_opts)
               \/ \E i \in 1..Len(gla_opts.l) : gla_opts.l[i] \notin {TAtom("positive"), TAtom("monotonic")}
            THEN SysBad
            \* (an integer that is no longer what the BEAM's would be -- one
            \* without positive that is not negative, which is also one a
            \* call with positive gave, or one above MaxInt -- stops the run
            \* at the bound of integers)
            ELSE LET gla_pos == \E i \in 1..Len(gla_opts.l) : gla_opts.l[i] = TAtom("positive")
                     gla_v   == IF gla_pos THEN gla_n ELSE MinInt + gla_n
                 IN IF (gla_pos /\ gla_v > MaxInt) \/ (~gla_pos /\ gla_v >= 0)
                    THEN [kind |-> "intover"]
                    ELSE SysOk(TInt(gla_v), [sys EXCEPT !.uniq[NodeAt(p)] = @ + 1], mb)
    [] op \in {"rg_register", "rg_unregister", "rg_lookup", "rg_keys", "rg_count", "rg_own", "rg_set",
                "rg_meta", "rg_put_meta", "rg_whereis"} ->
         LET known == {e \in sys.rgk : e.name = g2[1] /\ Alive(e.owner)}
         IN  IF known = {} THEN IF op = "rg_set" THEN SysBad ELSE SysRaise(TAtom("error"), TAtom("gla_unknown_registry"))
             ELSE
             LET k    == CHOOSE e \in known : TRUE
                 \* (the entries of a process that has ended are there until
                 \* the registry has heard of it, RgForget: lookup, keys and
                 \* count still show them; a key of theirs can be taken)
                 seen == {e \in sys.rg : e.reg = g2[1]}
                 here == {e \in seen : Alive(e.pid)}
                 mine == {e \in here : e.pid = p /\ e.key = g2[2]}
             IN  \* (the link to the partition is made and taken away whole,
                 \* sys.links: not where the process itself has linked or
                 \* unlinked the partition and a half is left, sys.flk)
                 IF GlaAsyncSignals /\ op \in {"rg_register", "rg_unregister"}
                    /\ (<<p, k.owner>> \in sys.flk \/ <<k.owner, p>> \in sys.flk)
                 THEN SysUnsup("Registry.register/3 or unregister/2 of a process that has linked or unlinked the registry's partition itself, with async_signals: true")
                 ELSE
                 CASE op = "rg_register" ->
                        LET taken == {e \in here : e.key = g2[2]}
                        IN  IF k.kind = TAtom("unique") /\ taken # {}
                            THEN SysOk(TTup(<<TAtom("error"),
                                              TTup(<<TAtom("already_registered"),
                                                     TPid((CHOOSE e \in taken : TRUE).pid)>>)>>), sys, mb)
                            ELSE IF mine # {}
                            THEN SysUnsup("the same key registered twice by one process in a :duplicate registry")
                            ELSE LET kept == RgPack({e \in sys.rg : ~(k.kind = TAtom("unique") /\ e \in seen
                                                                         /\ e.key = g2[2])})
                                 IN
                                 SysOk(TTup(<<TAtom("ok"), TPid(k.owner)>>),
                                       [sys EXCEPT !.rgp = @ \cup {RgPidRow(@, g2[1], g2[2], p, k.owner)},
                                                   !.rg = kept
                                                          \cup {[reg |-> g2[1], key |-> g2[2], pid |-> p,
                                                                   val |-> g2[3], owner |-> k.owner,
                                                                   n |-> Cardinality({f \in kept : f.reg = g2[1]})]},
                                                   !.links = @ \cup {{p, k.owner}}], mb)
                   [] op = "rg_unregister" ->
                        \* (with its last key the link to the registry's
                        \* partition goes)
                        SysOk(TAtom("ok"),
                              [sys EXCEPT !.rg = RgPack(@ \ mine),
                                          !.rgp = RgPack({e \in @ : ~(e.reg = g2[1] /\ e.pid = p /\ e.key = g2[2])}),
                                          !.links = IF \E e \in sys.rgp : e.reg = g2[1] /\ e.pid = p /\ e.key # g2[2]
                                                    THEN @ ELSE @ \ {{p, k.owner}}], mb)
                   [] op = "rg_lookup" ->
                        SysOk(TList(RgSeq({e \in seen : e.key = g2[2]})), sys, mb)
                   [] op = "rg_keys" ->
                        IF ~IsPid(g2[2]) THEN SysBad
                        ELSE SysOk(TList(RgKeys({e \in sys.rgp : e.reg = g2[1] /\ e.pid = PidOf(g2[2])})), sys, mb)
                   [] op = "rg_count" -> SysOk(TInt(Cardinality(seen)), sys, mb)
                   [] op = "rg_meta" ->         \* meta(registry, key): {ok, value} or error
                        LET hit == {e \in sys.rgm : e.reg = g2[1] /\ e.key = g2[2] /\ e.owner = k.owner}
                        IN  IF hit = {} THEN SysOk(TAtom("error"), sys, mb)
                            ELSE SysOk(TTup(<<TAtom("ok"), (CHOOSE e \in hit : TRUE).val>>), sys, mb)
                   [] op = "rg_put_meta" ->
                        SysOk(TAtom("ok"),
                              [sys EXCEPT !.rgm = {e \in @ : e.reg # g2[1] \/ e.key # g2[2]} \cup
                                                   {[reg |-> g2[1], key |-> g2[2], val |-> g2[3],
                                                     owner |-> k.owner]}], mb)
                   \* (update_value/3 is for unique registries: ArgumentError)
                   [] op \in {"rg_own", "rg_set"} /\ k.kind # TAtom("unique") -> SysBad
                   [] op = "rg_own" ->
                        SysOk(TList(IF mine = {} THEN <<>> ELSE <<(CHOOSE e \in mine : TRUE).val>>), sys, mb)
                   \* whereis_name/1: of a unique registry, and a process that is alive
                   [] op = "rg_whereis" ->
                        IF k.kind # TAtom("unique") THEN SysBad
                        ELSE LET hit == {e \in here : e.key = g2[2]}
                             IN  SysOk(IF hit = {} THEN TAtom("undefined")
                                       ELSE TPid((CHOOSE e \in hit : TRUE).pid), sys, mb)
                   [] OTHER ->          \* rg_set(registry, key, value)
                        \* (update_value/3 writes the entry whether or not its
                        \* function left it there)
                        SysOk(TAtom("ok"),
                              [sys EXCEPT !.rg =
                                 IF mine # {} THEN (@ \ mine) \cup {[e EXCEPT !.val = g2[3]] : e \in mine}
                                 ELSE LET rest == RgPack({e \in @ : e.reg # g2[1] \/ e.key # g2[2]})
                                      IN rest \cup {[reg |-> g2[1], key |-> g2[2], pid |-> p, val |-> g2[3],
                                                   owner |-> k.owner, n |-> Cardinality({e \in rest : e.reg = g2[1]})]}], mb)
    \* ---- pg (GlaPlus.Models.Pg) -------------------------------------------
    \* (pg_leave_strict: leave of OTP 29, where a scope that is not there
    \* is badarg)
    [] op \in {"pg_watch", "pg_unwatch"} ->
         LET scope == PgScope(p, g2[1])
             rows == IF GlaNodes = {} THEN PgLocal(sys, scope) ELSE pgNet[scope].seen
             gla_hollow == IF GlaNodes = {} THEN {} ELSE pgNet[scope].pg_hollow
             gone == {w \in sys.pgWatch : w.scope = scope /\ w.ref = g2[2]}
         IN IF scope = NoProc THEN SysOk(TAtom("noproc"), sys, mb)
            ELSE IF op = "pg_watch" THEN PgWatch(p, scope, rows, gla_hollow, g2[2], mb)
            ELSE SysOk(IF gone = {} THEN False ELSE True, [sys EXCEPT !.pgWatch = @ \ gone], mb)
    \* (pg_members_any: get_members where the order of the list makes no difference)
    [] op \in {"pg_join", "pg_leave", "pg_leave_strict", "pg_members", "pg_members_any", "pg_local", "pg_groups"} ->
         \* no such scope: the members of a group are nobody; join and leave
         \* are calls to a server that is not there
         LET scope == PgScope(p, g2[1])
             rows == IF scope = NoProc THEN {} ELSE IF GlaNodes = {} THEN PgLocal(sys, scope) ELSE pgNet[scope].seen
         IN IF scope = NoProc /\ op \in {"pg_members", "pg_members_any", "pg_local"}
         THEN SysOk(Nil, sys, mb)
         ELSE IF scope = NoProc /\ op \in {"pg_join", "pg_leave"}
         THEN SysRaise(TAtom("exit"),
                       TTup(<<TAtom("noproc"),
                              TTup(<<TAtom("gen_server"), TAtom("call"),
                                     TList(<<g2[1],
                                             \* (OTP 29 asks data_publisher; leave does not get here then)
                                             IF GlaOtp >= 29
                                             THEN TTup(<<TAtom("update"),
                                                         TList(<<TTup(<<g2[2], IF IsPid(g2[3]) THEN TList(<<g2[3]>>) ELSE g2[3], Nil>>)>>)>>)
                                             ELSE TTup(<<TAtom(IF op = "pg_join" THEN "join_local" ELSE "leave_local"),
                                                         g2[2], g2[3]>>),
                                             TAtom("infinity")>>)>>)>>))
         ELSE IF scope = NoProc THEN SysBad
         ELSE IF op = "pg_members_any" /\ ~GlaPgEager
         THEN SysOk(TList(PgAnySeq({e \in rows : e[2] = g2[2]})), sys, mb)
         ELSE IF op \in {"pg_members", "pg_members_any", "pg_local"}
         THEN SysOk(TList(PgSeq({e \in (IF op = "pg_local" THEN PgLocal(sys, scope) ELSE rows) : e[2] = g2[2]})), sys, mb)
         ELSE IF op = "pg_groups"
         THEN SysOk(TList(SortTermSet({e[2] : e \in rows} \cup (IF GlaNodes = {} THEN {} ELSE pgNet[scope].pg_hollow))),
                    sys, mb)
         ELSE LET lst  == IF IsPid(g2[3]) THEN <<g2[3]>>
                          ELSE IF IsList(g2[3]) /\ \A i \in 1..Len(g2[3].l) : IsPid(g2[3].l[i])
                          THEN g2[3].l ELSE <<TAtom("$none")>>
                  ok   == \A i \in 1..Len(lst) : IsPid(lst[i])
                  who  == {PidOf(lst[i]) : i \in 1..Len(lst)}
                  in   == {e \in sys.pg : e[1] = scope /\ e[2] = g2[2]}
                  \* (a list goes in front of the members in its own order)
                  ents == {<<scope, g2[2], PidOf(lst[i]), Cardinality(in) + Len(lst) - i>> :
                             i \in 1..Len(lst)}
                  out  == {e \in in : e[3] \in who}
                  gla_said == IF GlaNodes # {} /\ GlaPgWatched /\ Len(lst) > 1 THEN <<scope, g2[2], lst>> ELSE <<>>
              IN  IF ~ok THEN SysBad
                  \* (pg makes the group, with nobody in it)
                  ELSE IF op = "pg_join" /\ lst = <<>>
                  THEN SysUnsup("pg:join with an empty list of processes is not modelled")
                  ELSE IF op = "pg_join"
                  THEN (IF out # {} \/ Cardinality(who) # Len(lst)
                        THEN SysUnsup("a process joining a pg group it is in already is not modelled")
                        ELSE PgNotify(SysOk(TAtom("ok"), [sys EXCEPT !.pg = @ \cup ents, !.pg_said = <<>>], mb),
                                      scope, "join", g2[2], lst))
                  ELSE (IF out = {} THEN SysOk(TAtom("not_joined"), sys, mb)
                        ELSE PgNotify(SysOk(TAtom("ok"), [sys EXCEPT !.pg = PgPack(@ \ out), !.pg_said = gla_said], mb),
                                      scope, "leave", g2[2], lst))
    [] op \in {"gn_register", "gn_replace"} ->
         IF ~IsPid(g2[2]) \/ PidOf(g2[2]) \notin Procs THEN SysUnsup("global registration of an external pid")
         ELSE LET q == PidOf(g2[2])
              IN IF ManyNodes /\ Apart(p, NodeAt(q)) THEN SysUnsup("a global name for a disconnected pid")
                 ELSE IF op = "gn_register" /\ (GnOwner(p, g2[1]) # NoProc \/ \E e \in GnLocal(p) : e.pid = q)
                 THEN SysOk(TAtom("no"), sys, mb)
                 ELSE GnBegin(p, g2[1], q, g2[3], mb)
    [] op = "gn_remove" -> IF GnOwner(p, g2[1]) = NoProc THEN SysOk(TAtom("ok"), sys, mb)
                           ELSE GnBegin(p, g2[1], NoProc, GnDefault, mb)
    [] op = "gn_lookup" -> LET q == GnOwner(p, g2[1])
                           IN SysOk(IF q = NoProc THEN TAtom("undefined") ELSE TPid(q), sys, mb)
    [] op = "gn_names" -> SysOk(TList(NodeSeq({e.name : e \in GnLocal(p)})), sys, mb)
    [] op = "gn_done" -> SysOk(TAtom("yes"), sys, mb)
    [] op = "gn_sync" -> SysOk(TAtom("ok"), sys, mb)
    [] op = "gl_contact" ->
         LET site == g2[2]
             x == [by |-> p, site |-> site, id |-> g2[1], op |-> g2[3], phase |-> "sent", ok |-> False]
             s == IF site = NodeAt(p) THEN sys ELSE Connect(sys, {NodeAt(p), site})
         IN IF site \notin GlaNodes THEN SysUnsup("a lock of :global on a node outside the scenario")
            \* (the registrar's and the locker's own: it would hold them up)
            ELSE IF Elem(g2[1], 1) = TAtom("global") THEN SysUnsup("a lock of :global on the resource :global")
            ELSE IF Apart(p, site) THEN SysOk(False, sys, mb)
            ELSE SysOk(True, [s EXCEPT !.glCalls = @ \cup {x}], mb)
    [] op = "gl_reply" ->
         \* GnBusy waits for all surviving replies. BadNodes are ignored.
         \* On refusal global rolls back only the nodes that answered true.
         LET gla_replies == {x \in sys.glCalls : x.by = p}
             gla_grants == {x.site : x \in {y \in gla_replies : y.ok = True}}
             v == IF \E x \in gla_replies : x.ok = False
                  THEN TList(SelectSeq(g2[1].l, LAMBDA site : site \in gla_grants)) ELSE True
         IN SysOk(v, [sys EXCEPT !.glCalls = @ \ gla_replies], mb)
    [] op \in {"gl_set", "gl_del", "gl_available"} ->
         LET d == GlDecide(p, g2[1], g2[2], IF op = "gl_del" THEN TAtom("del") ELSE TAtom("set"))
         IN SysOk(d.ok, IF op = "gl_available" THEN sys ELSE [sys EXCEPT !.gl = d.locks], mb)
    [] op = "stopreq" ->
         LET dest == g2[1]
             req == [k |-> "stop", from |-> p, ref |-> RefOf(g2[3]), reason |-> g2[2]]
         IN  IF FarPid(p, dest) \/ FarName(p, dest)
             \* gen:do_call sends with noconnect, behind the monitor.
             THEN IF {NodeAt(p), AddrNode(p, dest)} \notin sys.conn \cup sys.connecting
                  THEN SysOk(TAtom("ok"), sys, mb)
                  ELSE IF NameCarrier(sys, p, dest) = NoProc
                  THEN SysUnsup("a stop request to a node without a process")
                  ELSE SysOk(TAtom("ok"), [sys EXCEPT
                            !.atag = @ \cup {req.ref},
                            !.doomed = @ \cup {NamedSignal(sys, p, dest, req, "mail")}], mb)
             \* (to a node that is not there: the monitor says so)
             ELSE IF GlaNowhere(dest) THEN SysOk(TAtom("ok"), sys, mb)
             ELSE IF ~IsPid(dest) THEN SysBad
             ELSE IF ~Alive(PidOf(dest)) THEN SysOk(TAtom("ok"), sys, mb)
             ELSE IF GlaLater(p, PidOf(dest))
             THEN SysOk(TAtom("ok"), [sys EXCEPT !.doomed = @ \cup {Signal(p, PidOf(dest), req, "mail")}], mb)
             ELSE SysEnq(TAtom("ok"), sys, mb, PidOf(dest), req)
    [] op = "stop_timeout" ->
         SysUnsup("GenServer.stop with a timeout that is neither a time nor infinity")
    [] OTHER -> SysUnsup("a system call that is not modelled")

RECURSIVE EnqSet(_, _)
EnqSet(mb, S) ==      \* S: set of <<receiver, message>>
  IF S = {} THEN [mb |-> mb, over |-> <<>>]
  ELSE LET x == CHOOSE x \in S : TRUE
       IN  IF Len(mb[x[1]]) >= MaxMailbox THEN [mb |-> mb, over |-> <<x[1]>>]
           ELSE EnqSet([mb EXCEPT ![x[1]] = Append(@, x[2])], S \ {x})

-----------------------------------------------------------------------------
(* gen_statem. The state of the process is {state, data}. An event is      *)
(* [type, content], with the types gen_statem uses: {call, From}, cast,    *)
(* info, internal, state_timeout, {timeout, Name}, timeout.                *)
SmEvent(m) ==
  CASE m.k = "call"  -> [type |-> TTup(<<TAtom("call"),
                                         TTup(<<TPid(m.from), TagTerm(m.ref)>>)>>),
                         content |-> m.req]
    [] m.k = "oddcall" -> [type |-> TTup(<<TAtom("call"), m.from>>), content |-> m.req]
    [] m.k = "cast"  -> [type |-> TAtom("cast"), content |-> m.req]
    [] m.k = "event" -> [type |-> m.type, content |-> m.content]
    [] m.k = "info"  -> [type |-> TAtom("info"), content |-> m.msg]
    [] OTHER         -> [type |-> TAtom("info"),
                         content |-> TTup(<<TagTerm(m.ref), m.val>>)]

\* ("keep": not a term, so that no state or data of a program is taken for it)
SmKeep == [gla_keep |-> TRUE]
SmActs(a) == IF IsList(a) THEN a.l ELSE <<a>>
SmForm(s, d, a) == [kind |-> "go", state |-> s, data |-> d, acts |-> SmActs(a), reason |-> NoneT]
SmStop(r, d, a) == [kind |-> "stop", state |-> SmKeep, data |-> d, acts |-> SmActs(a), reason |-> r]
\* why: the reason gen_statem ends with, {bad_..., What}
SmBadR(why, x) == [kind |-> "bad", why |-> TTup(<<TAtom(why), x>>)]
SmUnsup(text) == [kind |-> "unsup", text |-> text]

SmRepeats(v) == \/ v = TAtom("repeat_state_and_data")
                \/ IsTagged(v, 2, "repeat_state") \/ IsTagged(v, 3, "repeat_state")
                \/ IsTagged(v, 2, "repeat_state_and_data")

(* What a callback returned (init: what init/1 returned). *)
SmParse(v, init) ==
  IF init
  THEN (IF IsTagged(v, 3, "ok") THEN SmForm(Elem(v, 2), Elem(v, 3), Nil)
        ELSE IF IsTagged(v, 4, "ok") THEN SmForm(Elem(v, 2), Elem(v, 3), Elem(v, 4))
        ELSE IF IsTagged(v, 2, "stop") THEN SmStop(Elem(v, 2), SmKeep, Nil)
        ELSE IF v = TAtom("ignore") \/ IsTagged(v, 2, "error")
        THEN SmStop(TAtom("normal"), SmKeep, Nil)
        ELSE SmBadR("bad_return_from_init", v))
  ELSE IF IsTagged(v, 3, "next_state") THEN SmForm(Elem(v, 2), Elem(v, 3), Nil)
  ELSE IF IsTagged(v, 4, "next_state") THEN SmForm(Elem(v, 2), Elem(v, 3), Elem(v, 4))
  ELSE IF IsTagged(v, 2, "keep_state") THEN SmForm(SmKeep, Elem(v, 2), Nil)
  ELSE IF IsTagged(v, 3, "keep_state") THEN SmForm(SmKeep, Elem(v, 2), Elem(v, 3))
  ELSE IF v = TAtom("keep_state_and_data") THEN SmForm(SmKeep, SmKeep, Nil)
  ELSE IF IsTagged(v, 2, "keep_state_and_data") THEN SmForm(SmKeep, SmKeep, Elem(v, 2))
  ELSE IF v = TAtom("stop") THEN SmStop(TAtom("normal"), SmKeep, Nil)
  ELSE IF IsTagged(v, 2, "stop") THEN SmStop(Elem(v, 2), SmKeep, Nil)
  ELSE IF IsTagged(v, 3, "stop") THEN SmStop(Elem(v, 2), Elem(v, 3), Nil)
  ELSE IF IsTagged(v, 3, "stop_and_reply") THEN SmStop(Elem(v, 2), SmKeep, Elem(v, 3))
  ELSE IF IsTagged(v, 4, "stop_and_reply") THEN SmStop(Elem(v, 2), Elem(v, 4), Elem(v, 3))
  \* repeat_state: keep_state, and the state enter call once more
  ELSE IF IsTagged(v, 2, "repeat_state") THEN SmForm(SmKeep, Elem(v, 2), Nil)
  ELSE IF IsTagged(v, 3, "repeat_state") THEN SmForm(SmKeep, Elem(v, 2), Elem(v, 3))
  ELSE IF v = TAtom("repeat_state_and_data") THEN SmForm(SmKeep, SmKeep, Nil)
  ELSE IF IsTagged(v, 2, "repeat_state_and_data") THEN SmForm(SmKeep, SmKeep, Elem(v, 2))
  ELSE SmBadR("bad_return_from_state_function", v)

ActReply(a) == /\ IsTagged(a, 3, "reply") /\ IsTup(Elem(a, 2), 2)
               /\ IsPid(Elem(Elem(a, 2), 1))
ActPost(a)   == a = TAtom("postpone") \/ a = TTup(<<TAtom("postpone"), True>>)
EventType(t) == \/ t \in {TAtom("cast"), TAtom("info"), TAtom("internal"), TAtom("timeout"), TAtom("state_timeout")}
                \/ IsTagged(t, 2, "timeout")
                \/ IsTagged(t, 2, "call") /\ IsTup(Elem(t, 2), 2) /\ IsPid(Elem(Elem(t, 2), 1))
ActNext(a)   == IsTagged(a, 3, "next_event")
ActStateT(a) == IsTagged(a, 3, "state_timeout")
ActNamedT(a) == IsTup(a, 3) /\ IsTagged(Elem(a, 1), 2, "timeout")
ActEventT(a) == IsTagged(a, 3, "timeout") \/ IsInt(a) \/ a = TAtom("infinity")
ActTimer(a)  == ActStateT(a) \/ ActNamedT(a) \/ ActEventT(a)
ActUnpost(a) == a = TTup(<<TAtom("postpone"), False>>)
ActNoop(a)   == \/ a = TAtom("hibernate") \/ IsTagged(a, 2, "hibernate") \/ ActUnpost(a)
ActKnown(a)  == ActReply(a) \/ ActPost(a) \/ ActNext(a) \/ ActTimer(a) \/ ActNoop(a)
\* the time of a timeout action
ActTime(a)   == IF IsInt(a) \/ a = TAtom("infinity") THEN a ELSE Elem(a, 2)
ActTimeOk(a) == ActTime(a) = TAtom("infinity") \/ (IsInt(ActTime(a)) /\ ActTime(a).i >= 0)

SmBare(a) == IsInt(a) \/ a = TAtom("infinity")     \* the short form of an event timeout
SmTimer(p, a) ==
  [ref  |-> <<p, IF ActStateT(a) THEN -1 ELSE IF ActNamedT(a) THEN -3 ELSE -2>>,
   to   |-> TPid(p),
   ev   |-> IF ActStateT(a) THEN TAtom("state_timeout")
            ELSE IF ActNamedT(a) THEN Elem(a, 1) ELSE TAtom("timeout"),
   nm   |-> IF ActNamedT(a) THEN Elem(Elem(a, 1), 2) ELSE NoneT,
   gone |-> FALSE,
   ack  |-> NoProc,
   kind |-> "sm",
   done |-> FALSE,
   fly  |-> FALSE,
   at   |-> sys.now + (IF SmBare(a) THEN (IF IsInt(a) THEN a.i ELSE 0)
                       ELSE IF IsInt(Elem(a, 2)) THEN Elem(a, 2).i ELSE 0),
   time |-> IF SmBare(a) THEN a ELSE Elem(a, 2),
   msg  |-> IF SmBare(a) THEN a ELSE Elem(a, 3)]

(* The effect of a callback's return: new state and data, replies to send, *)
(* and the new sys (event queue, postponed events, timeouts).              *)
(*   - next_event events are handled first, in the order given;            *)
(*   - when the state changes, postponed events are retried before the     *)
(*     mailbox, and the state timeout is cancelled;                        *)
(*   - any event cancels the event timeout;                                *)
(*   - a timeout of 0 is an event at once, without a timer.                *)
\* {Timeout, cancel} is that timeout with the time infinity
SmCancel(a) ==
  IF IsTup(a, 2) /\ Elem(a, 2) = TAtom("cancel")
     /\ (Elem(a, 1) \in {TAtom("state_timeout"), TAtom("timeout")} \/ IsTagged(Elem(a, 1), 2, "timeout"))
  THEN TTup(<<Elem(a, 1), TAtom("infinity"), TAtom("undefined")>>)
  ELSE a
SmResult(p, v, ctx, mb) ==
  LET f0 == SmParse(v, ctx.k = "sminit")
      f  == IF f0.kind \in {"bad", "unsup"} THEN f0
            ELSE [f0 EXCEPT !.acts = [i \in 1..Len(@) |-> SmCancel(@[i])]]
      enter == "enter" \in DOMAIN ctx
      init == ctx.k = "sminit"
      gla_prior == IF init THEN TTup(<<NoneT, NoneT>>) ELSE st[p]
      gla_state == IF f.state = SmKeep THEN Elem(gla_prior, 1) ELSE f.state
      data == IF f.data = SmKeep THEN Elem(gla_prior, 2) ELSE f.data
      bad(a) == CASE f.kind = "stop" /\ ~ActReply(a) -> "bad_reply_action_from_state_function"
                  \* (a state enter call may insert no event, of whatever type.
                  \* It may not postpone; gen_statem has that reason for the
                  \* atom only, {postpone, true} is an action it does not know)
                  [] enter /\ (a = TAtom("postpone") \/ ActNext(a)) -> "bad_state_enter_action_from_state_function"
                  [] enter /\ ActPost(a) -> "bad_action_from_state_function"
                  [] ActNext(a) /\ ~EventType(Elem(a, 2)) -> "bad_action_from_state_function"
                  [] IsTagged(a, 2, "hibernate") /\ ~IsBool(Elem(a, 2)) -> "bad_action_from_state_function"
                  [] ActTimer(a) /\ ~ActTimeOk(a) /\ ActTime(a) # TAtom("update") -> "bad_action_from_state_function"
                  \* (gen_statem:from/1: a reply is for {Pid, _})
                  [] IsTagged(a, 3, "reply") /\ ~(IsTup(Elem(a, 2), 2) /\ IsPid(Elem(Elem(a, 2), 1))) -> "bad_action_from_state_function"
                  [] ~ActKnown(a) -> "unsupported"
                  [] OTHER -> ""
      gla_invalid == {i \in 1..Len(f.acts) : bad(f.acts[i]) # ""}
      replies(acts) == LET rp == SelectSeq(acts, ActReply)
                       IN [i \in 1..Len(rp) |-> <<ReplyDest(PidOf(Elem(Elem(rp[i], 2), 1)), TagRef(Elem(Elem(rp[i], 2), 2))),
                             [k |-> "reply", ref |-> TagRef(Elem(Elem(rp[i], 2), 2)), val |-> Elem(rp[i], 3)]>>]
  IN  IF f.kind \in {"bad", "unsup"} THEN f
      ELSE IF enter /\ f.kind = "go" /\ f.state # SmKeep /\ f.state # Elem(st[p], 1)
      THEN SmBadR("bad_state_enter_return_from_state_function", v)
      ELSE IF gla_invalid # {}
      THEN LET n == CHOOSE i \in gla_invalid : \A j \in gla_invalid : i <= j
               why == bad(f.acts[n])
           IN IF why = "unsupported" THEN SmUnsup("a gen_statem action that is not modelled")
              ELSE [kind |-> "bad", why |-> TTup(<<TAtom(why), f0.acts[n]>>),
                    pre |-> replies(SubSeq(f.acts, 1, n - 1)), state |-> TTup(<<gla_state, data>>)]
      ELSE
        LET acts    == f.acts
            old     == IF init THEN NoneT ELSE Elem(st[p], 1)
            changed == gla_state # old /\ ~init
            sm      == sys.sm[p]
            gla_unposted == \E i \in 1..Len(acts) : ActUnpost(acts[i])
            restq0  == IF enter /\ ctx.posted > 0 /\ gla_unposted
                       THEN RemoveAt(sm.q, ctx.posted)
                       ELSE IF ~init /\ ~enter /\ ctx.internal THEN Tail(sm.q) ELSE sm.q
            \* (the last of postpone and {postpone, false} counts; a timeout
            \* of 0 that is postponed is an event like any other from then on)
            pset    == {i \in 1..Len(acts) : ActPost(acts[i]) \/ ActUnpost(acts[i])}
            posted  == pset # {} /\ ActPost(acts[CHOOSE i \in pset : \A j \in pset : j <= i])
            post1   == IF ~init /\ posted
                       THEN Append(sm.post, [type |-> ctx.ev.type, content |-> ctx.ev.content])
                       \* ({postpone, false} of the enter call after repeat_state)
                       ELSE IF enter /\ ctx.posted < 0 /\ gla_unposted
                       THEN RemoveAt(sm.post, -ctx.posted)
                       ELSE sm.post
            nx      == SelectSeq(acts, ActNext)
            nexts   == [i \in 1..Len(nx) |-> [type |-> Elem(nx[i], 2), content |-> Elem(nx[i], 3)]]
            \* timeouts in the order given; a later one of the same kind (and
            \* name) replaces an earlier one before anything is started
            \* (gen_statem handles the timeouts of a callback and of the
            \* state enter calls that follow as one list, after the last of
            \* these calls: a timer runs from then on, and the time update
            \* is for what the callback asked for too. Until then they are
            \* in gla_acts)
            gla_own  == SelectSeq(acts, ActTimer)
            gla_enters == f.kind = "go" /\ SmEnters(p) /\ (SmRepeats(v) \/ (~enter /\ (init \/ changed)))
            gla_all == IF f.kind = "go" /\ "gla_acts" \in DOMAIN ctx THEN ctx.gla_acts \o gla_own ELSE gla_own
            Lasts(gla_tm) == SelectSeq([i \in 1..Len(gla_tm) |-> i],
                                       LAMBDA i : ~\E j \in (i + 1)..Len(gla_tm) :
                                                    gla_tm[j].ref = gla_tm[i].ref /\ gla_tm[j].nm = gla_tm[i].nm)
            \* (without those that a later one replaces: an enter call that
            \* is repeated for ever has finitely many states)
            gla_kept == LET gla_l == Lasts([i \in 1..Len(gla_all) |-> SmTimer(p, gla_all[i])])
                        IN [i \in 1..Len(gla_l) |-> gla_all[gla_l[i]]]
            ta      == IF gla_enters THEN <<>> ELSE gla_all
            tm      == [i \in 1..Len(ta) |-> SmTimer(p, ta[i])]
            lasts   == Lasts(tm)
            \* The time update: a timeout of that kind (and name) that is
            \* running -- a timer, a timeout of 0 in the queue, one that has
            \* fired and waits in the mailbox -- carries the new content
            \* from now on. If none is running it is a timeout of 0 with
            \* that content (gen_statem.erl, loop_timeouts_update).
            isUp(i) == tm[i].time = TAtom("update")
            lastsN  == SelectSeq(lasts, LAMBDA i : ~isUp(i))
            ups     == SelectSeq(lasts, isUp)
            news    == {tm[lastsN[i]] : i \in 1..Len(lastsN)}
            base    == (IF enter THEN <<>> ELSE <<[ref |-> <<p, -2>>, nm |-> NoneT]>>)
                       \o (IF changed THEN <<[ref |-> <<p, -1>>, nm |-> NoneT]>> ELSE <<>>)
            cancel  == base \o [i \in 1..Len(lastsN) |-> [ref |-> tm[lastsN[i]].ref, nm |-> tm[lastsN[i]].nm]]
            runs(u) == /\ ~\E i \in 1..Len(base) : base[i].ref = u.ref /\ base[i].nm = u.nm
                       /\ \/ \E t \in sys.timers : t.ref = u.ref /\ t.nm = u.nm
                          \/ \E i \in 1..Len(restq0) : /\ "zref" \in DOMAIN restq0[i]
                                                        /\ restq0[i].zref = u.ref /\ restq0[i].znm = u.nm
                          \/ \E i \in 1..Len(mb[p]) : /\ mb[p][i].k = "event"
                                                       /\ mb[p][i].ref = u.ref /\ mb[p][i].nm = u.nm
            upd     == {tm[ups[i]] : i \in {j \in 1..Len(ups) : runs(tm[ups[j]])}}
            Upd(ref, nm, was) == IF \E u \in upd : u.ref = ref /\ u.nm = nm
                                 THEN (CHOOSE u \in upd : u.ref = ref /\ u.nm = nm).msg ELSE was
            \* A timeout of 0 waits in the process's own queue, after the
            \* events that are there, and is a timeout still (zref, znm):
            \* what cancels or replaces a timer takes it out again -- a new
            \* time for it, a change of state for the state timeout, any
            \* event at all for the event timeout.
            gone(e) == "zref" \in DOMAIN e /\ \E i \in 1..Len(cancel) :
                          cancel[i].ref = e.zref /\ cancel[i].nm = e.znm
            restq1  == SelectSeq(restq0, LAMBDA e : ~gone(e))
            restq   == [i \in 1..Len(restq1) |->
                          IF "zref" \in DOMAIN restq1[i]
                          THEN [restq1[i] EXCEPT !.content = Upd(restq1[i].zref, restq1[i].znm, @)]
                          ELSE restq1[i]]
            front   == nexts \o (IF changed THEN post1 ELSE <<>>) \o restq
            zs      == SelectSeq(lasts, LAMBDA i : tm[i].time = TInt(0) \/ (isUp(i) /\ ~runs(tm[i])))
            zero    == [i \in 1..Len(zs) |-> [type |-> tm[zs[i]].ev, content |-> tm[zs[i]].msg,
                                               zref |-> tm[zs[i]].ref, znm |-> tm[zs[i]].nm]]
            kept0   == {t \in sys.timers :
                          ~ \/ ~enter /\ t.ref = <<p, -2>>
                            \/ changed /\ t.ref = <<p, -1>>
                            \/ \E u \in news : t.ref = u.ref /\ t.nm = u.nm}
            kept    == {[t EXCEPT !.msg = Upd(t.ref, t.nm, @)] : t \in kept0}
            armed   == {t \in news : IsInt(t.time) /\ t.time.i > 0}
        IN  [kind |-> f.kind, reason |-> f.reason, state |-> gla_state, data |-> data,
             gla_enters |-> gla_enters,
             posted |-> IF enter THEN IF gla_unposted THEN 0 ELSE ctx.posted
                        ELSE IF ~posted \/ init THEN 0 ELSE IF changed THEN Len(nexts) + Len(post1) ELSE -Len(post1),
             gla_acts |-> IF gla_enters THEN gla_kept ELSE <<>>,
             replies |-> replies(acts), cancel |-> cancel, upd |-> upd,
             sys |-> [sys EXCEPT
                        !.timers = kept \cup armed,
                        !.sm = [@ EXCEPT ![p] =
                                  [q    |-> front \o zero,
                                   post |-> IF changed THEN <<>> ELSE post1]]]]

\* (a result that is no result changes nothing)
SmSys(r) == IF "sys" \in DOMAIN r THEN r.sys ELSE sys

\* Replies of a gen_statem's actions, s a sequence of <<receiver, message>>:
\* those to this node go into the mailbox (Near, EnqSeq), those to another
\* node go on their way (FarSent), as the reply of a GenServer does
\* (FarReplied); one that finds the nodes apart is lost.
\* (async_signals: :all: Near is what p sends to itself, all else goes on
\* its way; what nobody would get when it arrives is dropped here)
Near(p, s) == IF GlaNodes = {} /\ ~GlaMailTravels THEN s ELSE SelectSeq(s, LAMBDA x : ~GlaAway(p, x[1]))
GlaNoTaker(p, x) == GlaLater(p, x[1]) /\ ~(Alive(x[1]) /\ (x[2].k = "reply" => ReplyLive(x[1], x[2].ref)))
RECURSIVE FarSent(_, _, _)
FarSent(s, p, seq) ==
  IF (GlaNodes = {} /\ ~GlaMailTravels) \/ seq = <<>> THEN s
  ELSE LET x == Head(seq)
       IN  IF ~GlaAway(p, x[1]) \/ GlaNoTaker(p, x) \/ Apart(p, NodeAt(x[1])) THEN FarSent(s, p, Tail(seq))
           ELSE FarSent([Dial(s, NodeAt(p), NodeAt(x[1])) EXCEPT
                           !.doomed = @ \cup {<<x[1], x[2], p, "mail", PosIn(s, p, x[1])>>}],
                        p, Tail(seq))
\* what a gen_statem sends with a callback's return (r: SmResult): the
\* answer to the process that started it, and the first reply
SmAck(ctx, val) == <<ctx.starter, [k |-> "reply", ref |-> ctx.sref, val |-> val]>>
SmTold(ctx) == ctx.k = "sminit" /\ "starter" \in DOMAIN ctx /\ Alive(ctx.starter) /\ ctx.sref \notin sys.late
SmReps(p, v, ctx, r) ==
  IF SmTold(ctx) /\ r.kind = "go" THEN <<SmAck(ctx, TTup(<<TAtom("ok"), TPid(p)>>))>> \o r.replies
  ELSE IF SmTold(ctx) /\ (v = TAtom("ignore") \/ IsTagged(v, 2, "error")) THEN <<SmAck(ctx, v)>>
  ELSE r.replies
\* ... and of these, what goes out in that step
\* (the answer of a start that failed is in the starter's mailbox at once,
\* see GlaStartHeard)
SmFirst(p, v, ctx, r) ==
  IF r.kind = "unsup" THEN <<>>
  ELSE IF r.kind = "bad"
  THEN (IF "pre" \notin DOMAIN r THEN <<>>
        ELSE IF SmTold(ctx) THEN <<SmAck(ctx, TTup(<<TAtom("ok"), TPid(p)>>))>> \o r.pre ELSE r.pre)
  ELSE IF r.kind = "stop" /\ SmTold(ctx) THEN <<>>
  ELSE LET reps == SmReps(p, v, ctx, r) IN IF reps = <<>> THEN <<>> ELSE <<Head(reps)>>
SmSysFar(p, v, ctx, mb) ==
  LET r == SmResult(p, v, ctx, mb) IN FarSent(SmSys(r), p, SmFirst(p, v, ctx, r))

RECURSIVE EnqSeq(_, _)
EnqSeq(mb, s) ==      \* s: sequence of <<receiver, message>>; the dead get nothing
  IF s = <<>> THEN [mb |-> mb, over |-> <<>>]
  ELSE IF ~Alive(Head(s)[1]) THEN EnqSeq(mb, Tail(s))
  ELSE IF Head(s)[2].k = "reply" /\ ~ReplyLive(Head(s)[1], Head(s)[2].ref) THEN EnqSeq(mb, Tail(s))
  ELSE IF Len(mb[Head(s)[1]]) >= MaxMailbox THEN [mb |-> mb, over |-> <<Head(s)[1]>>]
  ELSE EnqSeq([mb EXCEPT ![Head(s)[1]] = Append(@, Head(s)[2])], Tail(s))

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
    [] o.tag = "sys"   -> <<"sys", o.op, o.args>>
    [] o.tag = "recv"  -> <<"recv", o.after>>
    [] o.tag \in {"yield", "batch"} -> <<"yield">>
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
\* the end of terminate/2: the reply of {stop, Reason, Reply, State}, if
\* one waited for it, goes out with the exit
TermExit(p, reason, mb, ctx, lst) ==
  IF "rep" \in DOMAIN ctx /\ ~GlaAway(p, ctx.rep.to) /\ ReplyLive(ctx.rep.to, ctx.rep.ref)
  THEN IF Len(mb[ctx.rep.to]) >= MaxMailbox THEN Halt(<<"overflow", "mailbox", ctx.rep.to>>, lst)
       ELSE DoExit(p, reason,
                   [mb EXCEPT ![ctx.rep.to] =
                      Append(@, [k |-> "reply", ref |-> ctx.rep.ref, val |-> ctx.rep.val])], lst)
  ELSE DoExit(p, reason, mb, lst)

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

(* Exit and commit the state the callback returned with {:stop, ...}. A   *)
(* server with a terminate/2 of its own runs it first, with that state.    *)
DoStop(p, reason, s, mb, lst) ==
  IF HasTerm(p)
  THEN Local(p, mb, TermFrame(reason), s, lst)
  ELSE /\ status' = [status EXCEPT ![p] = [alive |-> FALSE, reason |-> reason]]
       /\ frame'  = [frame EXCEPT ![p] = DeadFrame]
       /\ mbox'   = [mb EXCEPT ![p] = <<>>]
       /\ st'     = [st EXCEPT ![p] = s]
       /\ last'   = lst
       /\ UNCHANGED <<result, refc, halt>>

\* handle_call/3 for a From that is no {Pid, Tag} (AsCall): {noreply, State}
\* is as for any call. gen:reply/2 with that From sends to a name, to an
\* alias in the tag or to nobody, or ends the server; and where the server
\* ends with an error, its report fails on that From if it is logged at all,
\* and the reason is function_clause then.
GlaOddHalt(lst) ==
  Halt(<<"unsupported", "a reply to a '$gen_call' message whose from is not {pid, tag}, or the end of the server while it handles one">>, lst)

(* An exception ends a callback: terminate/2 runs with the reason and the  *)
(* state as it was before the callback, then the process exits.            *)
Die(p, reason, mb, ctx, lst) ==
  IF ctx.k = "oddcall" THEN GlaOddHalt(lst)
  ELSE IF HasTerm(p) /\ ctx.k \in ServerKinds \cup {"statem"}
  THEN Local(p, mb, TermFrame(reason), st[p], lst)
  \* (terminate/2 itself raised: the process ends with that)
  ELSE IF ctx.k = "term" THEN TermExit(p, reason, mb, ctx, lst)
  ELSE DoExit(p, reason, mb, lst)

StackOf(ctx) == IF "stk" \in DOMAIN ctx THEN ctx.stk ELSE <<>>
WithStack(ctx, s) ==
  IF s = <<>> THEN IF "stk" \notin DOMAIN ctx THEN ctx
                   ELSE [x \in DOMAIN ctx \ {"stk"} |-> ctx[x]]
  ELSE [x \in DOMAIN ctx \cup {"stk"} |-> IF x = "stk" THEN s ELSE ctx[x]]
CustomTime(x) == GlaOtp >= 28 /\ \E n \in {3, 4} : IsTagged(x, n, "timeout") \/ IsTagged(x, n, "hibernate")
CustomOk(x) == /\ CustomTime(x)
               /\ \A i \in 1..Len(TimeOpts(x)) : IsTagged(TimeOpts(x)[i], 2, "abs") /\ IsBool(Elem(TimeOpts(x)[i], 2))
               /\ Elem(x, 2) = TAtom("infinity") \/ (IsInt(Elem(x, 2)) /\ (AbsTime(x) \/ Elem(x, 2).i >= 0))
ExtraOk(x) == \/ IsTagged(x, 2, "continue") \/ x = TAtom("infinity") \/ x = TAtom("hibernate")
              \/ IsInt(x) /\ x.i >= 0
              \/ CustomOk(x)
(* A server started under a global name, on nodes (gen.erl, init_it/7):    *)
(* the new process calls global:register_name/2 itself before init/1, as   *)
(* any registrar does (segment gla_naming of the generated module, then    *)
(* gla_naming_done). With the answer no it looks up who has the name, tells the  *)
(* starter {error, {already_started, Pid}} and ends with normal            *)
(* (gla_taken). When init/1 gives no server or raises, it calls            *)
(* global:unregister_name/1 before it tells the starter or ends (the       *)
(* segments gla_unname, gla_unnamed, which goes on with the outcome o).    *)
(* So does one with a name {:via, Module, Name}, by Module's functions,     *)
(* which run through return frames: gla_via, gla_via_named, and at a       *)
(* failed init/1 gla_via_unname, gla_via_unnamed (GlaNameGone: the name is *)
(* dealt with). An exception in Module's functions is none of init/1: it   *)
(* ends the process, whatever its class, and nothing is unregistered.      *)
GlaViaPhase(ctx) == LET s == StackOf(ctx) IN s # <<>> /\ s[Len(s)].k \in {"gla_via_named", "gla_via_unnamed"}
GlaNaming(p, ctx) ==
  /\ ctx.k \in {"init", "sminit"} /\ "name" \in DOMAIN ctx
  /\ \/ GlaNodes # {} /\ GlobalName(ctx.name) /\ frame[p].pc \notin {"gla_taken", "gla_unnamed"}
     \/ GlaViaName(ctx.name) /\ ~GlaViaPhase(ctx)
GlaInitOk(v, ctx) ==
  IF ctx.k = "init" THEN IsTagged(v, 2, "ok") \/ (IsTagged(v, 3, "ok") /\ ExtraOk(Elem(v, 3)))
  ELSE IsTagged(v, 3, "ok") \/ IsTagged(v, 4, "ok")
GlaUnname(p, o, mb, ctx, lst) ==
  Local(p, mb, [pc |-> IF GlaViaName(ctx.name) THEN "gla_via_unname" ELSE "gla_unname",
                env |-> IF GlaViaName(ctx.name) THEN [v |-> Elem(ctx.name, 2), n |-> Elem(ctx.name, 3), o |-> o]
                        ELSE [n |-> Elem(ctx.name, 2), o |-> o], wait |-> NoWait,
                ctx |-> WithStack(ctx, <<>>)], st[p], lst)

DieA(p, reason, arg, mb, ctx, lst) ==
  IF GlaNaming(p, ctx)
  THEN GlaUnname(p, [tag |-> "exit", reason |-> reason, class |-> TAtom("error"), raw |-> arg, loc |-> ""], mb, ctx, lst)
  ELSE IF HasTerm(p) /\ ctx.k = "statem"
  THEN Local(p, mb, TermFrameA(reason, arg), IF "enter" \in DOMAIN ctx THEN ctx.prior ELSE st[p], lst)
  \* an error in the init/1 of a gen_statem: start gives {error, Reason}
  \* with the reason as it was raised (a gen_server's has the stack
  \* trace, which is what the death of the process says)
  ELSE IF ctx.k = "sminit" /\ ~GlaViaPhase(ctx) /\ arg # reason /\ "starter" \in DOMAIN ctx /\ Alive(ctx.starter)
          /\ ctx.sref \notin sys.late
  THEN IF Len(mb[ctx.starter]) >= MaxMailbox THEN Halt(<<"overflow", "mailbox", ctx.starter>>, lst)
       ELSE DoExit(p, reason,
                   [mb EXCEPT ![ctx.starter] =
                      Append(@, [k |-> "reply", ref |-> ctx.sref,
                                 val |-> TTup(<<TAtom("error"), arg>>)])], lst)
  ELSE Die(p, reason, mb, ctx, lst)

(* What follows the state in a return: a timeout, :hibernate, or           *)
(* {:continue, Arg}.                                                       *)
\* (gen_server takes {timeout, Time, Message} and {hibernate, Time,
\* Message} from OTP 28; before, they are a bad return value)
Immediate(x) == CustomOk(x) /\ Elem(x, 2) = TInt(0) /\ ~AbsTime(x)
FrameAfter(x) == IF IsTagged(x, 2, "continue") THEN ContFrame(Elem(x, 2))
                 ELSE IF Immediate(x) THEN [ContFrame(Elem(x, 3)) EXCEPT !.pc = "timeout_zero"]
                 ELSE IdleFrame
(* The idle timeout a return asks for, or NoneT. *)
IdleOf(v, ctx) ==
  LET x == IF ctx.k = "init" /\ IsTagged(v, 3, "ok") THEN Elem(v, 3)
           ELSE IF ctx.k = "call" /\ IsTagged(v, 4, "reply") THEN Elem(v, 4)
           ELSE IF ctx.k \in ServerKinds /\ IsTagged(v, 3, "noreply") THEN Elem(v, 3)
           ELSE NoneT
  IN  IF IsInt(x) /\ x.i >= 0 THEN x
      ELSE IF CustomOk(x) /\ IsInt(Elem(x, 2)) /\ ~Immediate(x) THEN x
      ELSE NoneT

\* (terminate/2 runs with {bad_return_value, V} and the state as it was;
\* not after init/1)
BadReturn(p, v, mb, ctx, lst) == Die(p, TTup(<<TAtom("bad_return_value"), v>>), mb, ctx, lst)

(* What a callback's return value means, per kind of callback. *)
Return(p, v, mb, ctx, lst) ==
  CASE GlaNaming(p, ctx) /\ ~GlaInitOk(v, ctx) -> GlaUnname(p, [tag |-> "ret", val |-> v, loc |-> ""], mb, ctx, lst)
    [] ctx.k = "script" ->
         \* A process whose function returns exits with reason normal,
         \* unless the scenario keeps it alive (it stands for a process
         \* that goes on living, such as a test process).
         /\ result' = [result EXCEPT ![p] = v]
         /\ frame'  = [frame EXCEPT ![p] = DoneFrame]
         /\ mbox'   = IF p \in KeepAlive THEN mb ELSE [mb EXCEPT ![p] = <<>>]
         /\ status' = IF p \in KeepAlive THEN status
                      ELSE [status EXCEPT ![p] = [alive |-> FALSE, reason |-> TAtom("normal")]]
         /\ last'   = lst
         /\ UNCHANGED <<st, refc, halt>>
    [] ctx.k \in {"statem", "sminit"} ->
         LET r == SmResult(p, v, ctx, mb)
         IN  IF r.kind = "unsup" THEN Halt(<<"unsupported", r.text>>, lst)
             \* (gen_statem's own reasons: from init/1 as it is, from a
             \* callback as an error, after terminate/3)
             ELSE IF r.kind = "bad" /\ ctx.k = "sminit" /\ "pre" \notin DOMAIN r THEN DoExit(p, r.why, mb, lst)
             ELSE IF r.kind = "bad"
             THEN LET ack == IF ctx.k = "sminit" /\ "starter" \in DOMAIN ctx
                             THEN <<<<ctx.starter, [k |-> "reply", ref |-> ctx.sref, val |-> TTup(<<TAtom("ok"), TPid(p)>>)]>>>>
                             ELSE <<>>
                      sent == EnqSeq(mb, Near(p, ack \o (IF "pre" \in DOMAIN r THEN r.pre ELSE <<>>)))
                      reason == ExitReason(TAtom("error"), r.why)
                  IN  IF sent.over # <<>> THEN Halt(<<"overflow", "mailbox", sent.over[1]>>, lst)
                      ELSE IF HasTerm(p) /\ "state" \in DOMAIN r
                      THEN Local(p, sent.mb, TermFrameA(reason, r.why), r.state, lst)
                      ELSE IF ctx.k = "sminit" THEN DoExit(p, reason, sent.mb, lst)
                      \* (a result of a state enter call that is no result: the
                      \* state is already the new one; only an exception in
                      \* the call leaves terminate/3 the old one)
                      ELSE DieA(p, reason, r.why, sent.mb, [x \in DOMAIN ctx \ {"enter"} |-> ctx[x]], lst)
             ELSE \* a timeout that already fired and is still queued is
                  \* dropped when it is cancelled or replaced
                  LET live(m) == ~(m.k = "event" /\ \E i \in 1..Len(r.cancel) :
                                     r.cancel[i].ref = m.ref /\ r.cancel[i].nm = m.nm)
                      mb0 == SelectSeq(mb[p], live)
                      mb1 == [mb EXCEPT ![p] =
                                [i \in 1..Len(mb0) |->
                                   IF mb0[i].k = "event" /\ \E u \in r.upd : u.ref = mb0[i].ref /\ u.nm = mb0[i].nm
                                   THEN [mb0[i] EXCEPT !.content =
                                           (CHOOSE u \in r.upd : u.ref = mb0[i].ref /\ u.nm = mb0[i].nm).msg]
                                   ELSE mb0[i]]]
                      s   == TTup(<<r.state, r.data>>)
                      \* the first reply is sent with the return; any further
                      \* ones in steps of their own (SmFlush)
                      \* a gen_statem started during the run tells the process
                      \* that waits in start_link, as a GenServer does
                      reps == SmReps(p, v, ctx, r)
                      \* (a reply to another node goes on its way: SmSysFar)
                      e   == EnqSeq(mb1, IF reps = <<>> THEN <<>> ELSE IF r.kind = "stop" /\ SmTold(ctx) THEN <<Head(reps)>> ELSE Near(p, <<Head(reps)>>))
                      more == IF reps = <<>> THEN <<>> ELSE Tail(reps)
                      \* With state enter calls: after init/1 and after every
                      \* change of state the callback is called with enter and
                      \* the state it comes from, before any other event. An
                      \* enter call that returns repeat_state is made again
                      \* with the same old state (and terminate/3 is given,
                      \* after an exception, what was before the first one).
                      gla_again == "enter" \in DOMAIN ctx
                      from  == IF ctx.k = "sminit" THEN r.state ELSE IF gla_again THEN ctx.ev.content ELSE Elem(st[p], 1)
                      gla_before == IF ctx.k = "sminit" THEN s ELSE IF gla_again THEN ctx.prior ELSE st[p]
                      next  == IF r.gla_enters THEN EnterFrame(from, gla_before, r.posted, r.gla_acts) ELSE IdleFrame
                  IN  IF e.over # <<>> THEN Halt(<<"overflow", "mailbox", e.over[1]>>, lst)
                      ELSE IF more # <<>>
                      THEN Local(p, e.mb,
                                 [pc |-> "smflush", wait |-> NoWait, ctx |-> [k |-> "none"],
                                  env |-> [rest |-> more, stop |-> r.kind = "stop",
                                           reason |-> r.reason, next |-> next]],
                                 s, lst)
                      \* (no terminate/3 after init/1)
                      ELSE IF r.kind = "stop" /\ ctx.k = "sminit" THEN DoExit(p, r.reason, e.mb, lst)
                      ELSE IF r.kind = "stop" THEN DoStop(p, r.reason, s, e.mb, lst)
                      ELSE Local(p, e.mb, next, s, lst)
    [] ctx.k = "init" ->
         \* A GenServer started during the run tells the process that waits
         \* in start / start_link. When init/1 fails that process learns it
         \* from the death (StartDone).
         LET told == "starter" \in DOMAIN ctx /\ Alive(ctx.starter) /\ ctx.sref \notin sys.late
             ack(val) == [k |-> "reply", ref |-> ctx.sref, val |-> val]
             \* (async_signals: :all: the answer is on its way, FarReplies)
             up(fr, s) == IF told /\ ~GlaMailTravels
                          THEN EnqThen(p, ctx.starter, ack(TTup(<<TAtom("ok"), TPid(p)>>)),
                                       mb, fr, s, lst)
                          ELSE Local(p, mb, fr, s, lst)
         IN
         IF IsTagged(v, 2, "ok") THEN up(IdleFrame, Elem(v, 2))
         ELSE IF IsTagged(v, 3, "ok") /\ ExtraOk(Elem(v, 3))
         THEN up(FrameAfter(Elem(v, 3)), Elem(v, 2))
         ELSE IF IsTagged(v, 2, "stop") THEN DoExit(p, Elem(v, 2), mb, lst)
         \* (ignore; {error, Reason} of OTP 26: what start returns, and
         \* the process ends with normal)
         ELSE IF v = TAtom("ignore") \/ IsTagged(v, 2, "error")
         THEN IF ~told THEN DoExit(p, TAtom("normal"), mb, lst)
              ELSE IF Len(mb[ctx.starter]) >= MaxMailbox
              THEN Halt(<<"overflow", "mailbox", ctx.starter>>, lst)
              ELSE DoExit(p, TAtom("normal"),
                          [mb EXCEPT ![ctx.starter] = Append(@, ack(v))], lst)
         ELSE BadReturn(p, v, mb, ctx, lst)
    [] ctx.k = "call" ->
         LET to == ReplyDest(ctx.from, ctx.ref) IN
         IF IsTagged(v, 3, "reply") \/ (IsTagged(v, 4, "reply") /\ ExtraOk(Elem(v, 4)))
         THEN LET fr == IF Len(v.t) = 4 THEN FrameAfter(Elem(v, 4)) ELSE IdleFrame
              \* (to another node: on its way, see FarReplies)
              IN  IF ~GlaAway(p, to) /\ ReplyLive(to, ctx.ref)
                  THEN EnqThen(p, to,
                               [k |-> "reply", ref |-> ctx.ref, val |-> Elem(v, 2)],
                               mb, fr, Elem(v, 3), lst)
                  ELSE Local(p, mb, fr, Elem(v, 3), lst)
         ELSE IF IsTagged(v, 2, "noreply") THEN Local(p, mb, IdleFrame, Elem(v, 2), lst)
         ELSE IF IsTagged(v, 3, "noreply") /\ ExtraOk(Elem(v, 3))
         THEN Local(p, mb, FrameAfter(Elem(v, 3)), Elem(v, 2), lst)
         ELSE IF IsTagged(v, 4, "stop")   \* {:stop, reason, reply, state}
         THEN IF ~Remote(p, to) /\ ~ReplyLive(to, ctx.ref) THEN DoStop(p, Elem(v, 2), Elem(v, 4), mb, lst)
              ELSE IF ~GlaAway(p, to) /\ Len(mb[to]) >= MaxMailbox
              THEN Halt(<<"overflow", "mailbox", to>>, lst)
              \* (terminate/2 first, then the reply)
              ELSE IF HasTerm(p)
              THEN Local(p, mb, TermFrameR(Elem(v, 2), to, ctx.ref, Elem(v, 3)), Elem(v, 4), lst)
              ELSE IF GlaAway(p, to) THEN DoStop(p, Elem(v, 2), Elem(v, 4), mb, lst)
              ELSE DoStop(p, Elem(v, 2), Elem(v, 4),
                          [mb EXCEPT ![to] =
                             Append(@, [k |-> "reply", ref |-> ctx.ref, val |-> Elem(v, 3)])],
                          lst)
         ELSE IF IsTagged(v, 3, "stop") THEN DoStop(p, Elem(v, 2), Elem(v, 3), mb, lst)
         ELSE BadReturn(p, v, mb, ctx, lst)
    [] ctx.k = "term" ->   \* terminate/2 returned: the process ends
         TermExit(p, ctx.reason, mb, ctx, lst)
    [] ctx.k = "oddcall" /\ ~(IsTagged(v, 2, "noreply") \/ (IsTagged(v, 3, "noreply") /\ ExtraOk(Elem(v, 3)))) ->
         GlaOddHalt(lst)
    [] OTHER ->   \* cast, info, continue, a call without {pid, tag}
         IF IsTagged(v, 2, "noreply") THEN Local(p, mb, IdleFrame, Elem(v, 2), lst)
         ELSE IF IsTagged(v, 3, "noreply") /\ ExtraOk(Elem(v, 3))
         THEN Local(p, mb, FrameAfter(Elem(v, 3)), Elem(v, 2), lst)
         ELSE IF IsTagged(v, 3, "stop") THEN DoStop(p, Elem(v, 2), Elem(v, 3), mb, lst)
         ELSE BadReturn(p, v, mb, ctx, lst)

(* Return frames. Code called through a frame (a closure with effects, a  *)
(* call of a function with effects from inside itself) returns to the      *)
(* segment the frame names. The stack is kept with the process's context   *)
(* (field stk, absent when empty).                                         *)
CatchIdx(s) == LET m == {i \in 1..Len(s) : s[i].k \in CatchSegs}
               IN  IF m = {} THEN 0 ELSE CHOOSE i \in m : \A j \in m : i <= j

(* An exception raised by the effect itself (a call to a process that is   *)
(* gone, a send to a name nobody has). When the effect is inside a try,    *)
(* its continuation takes the exception: it finds class and reason in the  *)
(* field gla_raise of its environment and runs the handler.                *)
WithRaise(env, class, reason) ==
  [x \in DOMAIN env \cup {"gla_raise"} |-> IF x = "gla_raise" THEN <<class, reason>> ELSE env[x]]
(* Otherwise it goes up the stack of return frames to the nearest frame    *)
(* whose continuation is inside a try; with none, the process exits.       *)
Raise(p, o, class, reason, mb, ctx, lst) ==
  LET stk == StackOf(ctx)
      i   == CatchIdx(stk)
  IN  IF o.k \in CatchSegs
      THEN Local(p, mb, [pc |-> o.k, wait |-> NoWait, ctx |-> ctx,
                         env |-> WithRaise(o.env, class, reason)], st[p], lst)
      ELSE IF i > 0
      THEN Local(p, mb, [pc |-> stk[i].k, wait |-> NoWait,
                         ctx |-> WithStack(ctx, SubSeq(stk, i + 1, Len(stk))),
                         env |-> WithRaise(stk[i].env, class, reason)], st[p], lst)
      ELSE DieA(p, ExitReason(class, reason), RawReason(reason), mb, ctx, lst)

\* what the cast functions of GenServer, gen_server and gen_statem have a
\* clause for (anything else is a function_clause)
GlaCastDest(t) == GlaServerRef(t)
\* What gen:call/4 does with a term that is none of these (do_for_proc/2;
\* GlaGenTo has made X of {X, node()}): {_, Node} is a name of that node,
\* which only the monitor finds to be no name.
GlaGenBad(p, t) ==
  IF GlaServerRef(t) THEN ""
  ELSE IF ~(IsTup(t, 2) /\ IsAtom(Elem(t, 2))) THEN "function_clause"
  ELSE IF Elem(t, 2) = NodeAt(p) THEN "function_clause"
  ELSE IF GlaNodes = {} THEN "nodedown" ELSE "badarg"
MailDest(p, o) == IF o.tag = "cast" THEN ServerAt(p, o.to) ELSE IF IsRef(o.to) THEN AliasOf(RefOf(o.to)) ELSE ResAt(p, o.to)
\* to a name of another node: on its way to whoever has the name when it
\* arrives (step 119; {:global, Name} is a name of :global for a cast)
\* send/3 with noconnect to another node, and no link there or being made:
\* nothing is sent, no link is made, and the call returns noconnect
\* (erts_dsig_prepare in dist.c: a pending connection takes the signal)
GlaNoLink(p, o) == /\ o.tag = "send" /\ "gla_nc" \in DOMAIN o /\ o.gla_nc
                   /\ \/ GlaNowhere(o.to)
                      \/ RemoteAddress(p, o.to) /\ {NodeAt(p), AddrNode(p, o.to)} \notin sys.conn \cup sys.connecting
MailNamed(p, o) == /\ o.tag \in {"send", "cast"} /\ FarName(p, o.to) /\ ~(o.tag = "cast" /\ GlobalName(o.to))
                   /\ NameCarrier(sys, p, o.to) # NoProc
MailTo(p, o) == IF MailNamed(p, o) THEN NameCarrier(sys, p, o.to) ELSE MailDest(p, o)
WaitMail(p, o) == o.tag \in {"send", "cast"} /\ (MailNamed(p, o) \/ ((Between(p, MailDest(p, o)) # {} \/ GlaAway(p, MailDest(p, o))) /\ Alive(MailDest(p, o))))
MailOf(o) == IF o.tag = "cast" THEN [k |-> "cast", req |-> o.req]
             ELSE IF IsRef(o.to) THEN [k |-> "info", msg |-> o.msg, al |-> RefOf(o.to)]
             ELSE Info(o.msg)

(* A call to a server on another node (step 117).                          *)
(*                                                                         *)
(* The address says so: a pid of another node, {Name, Node} with another   *)
(* node, or a :global name whose process is on another node (GenServer.    *)
(* whereis/1 gives that pid).                                              *)
FarTarget(p, to) ==
  IF GlaNodes = {} THEN NoneT
  ELSE IF GlobalName(to)
  THEN (IF Remote(p, GnOwner(p, Elem(to, 2))) THEN TPid(GnOwner(p, Elem(to, 2))) ELSE NoneT)
  ELSE IF IsPid(to) THEN (IF Remote(p, PidOf(to)) THEN to ELSE NoneT)
  ELSE IF IsTup(to, 2) /\ IsAtom(Elem(to, 1)) /\ Elem(to, 2) \in GlaNodes /\ Elem(to, 2) # NodeAt(p) THEN to
  ELSE NoneT
FarNode(p, to) == IF GlobalName(to) THEN NodeAt(GnOwner(p, Elem(to, 2))) ELSE AddrNode(p, to)
(* What the call does to sys, as gen:do_call/4 does it:                    *)
(*   Mref = monitor(process, Server, [{alias, demonitor}])                 *)
(*   erlang:send(Server, {'$gen_call', {self(), [alias | Mref]}, Request}, *)
(*               [noconnect])                                              *)
(* The monitor is the kernel's own (SysCall): it makes the link when there *)
(* is none and auto_connect allows it, and gives noconnection when it does *)
(* not, or noproc for a server that is gone (step 120: when the answer of  *)
(* its node is back). The request is a                                     *)
(* message on its way like any other between nodes (Reap delivers it; a    *)
(* link that goes, or a node that stops, loses it). Sent with noconnect it *)
(* makes no link of its own: with no link and none made it is not sent.    *)
(* A name of another node is looked up by that node, when the monitor      *)
(* arrives and again when the request arrives (step 119, ReapNamed).       *)
FarCall(p, o, mb) ==
  LET q   == ServerAt(p, o.to)
      ref == <<p, refc[p]>>
      r   == SysCall(p, "monitor", <<TAtom("process"), FarTarget(p, o.to), AliasOpt("demonitor")>>, mb, o.loc)
      s   == [r.sys EXCEPT !.atag = @ \cup {ref}]
      req == [k |-> "call", from |-> p, ref |-> ref, req |-> o.req]
  IN  IF Apart(p, FarNode(p, o.to)) THEN s
      \* (to a name: behind the monitor, to whoever has the name then)
      ELSE IF ~GlobalName(o.to) /\ FarName(p, o.to) /\ NameCarrier(s, p, o.to) # NoProc
      THEN [s EXCEPT !.doomed = @ \cup {NamedSignal(s, p, o.to, req, "mail")}]
      ELSE IF q = NoProc \/ ~Alive(q) THEN s
      ELSE [s EXCEPT !.doomed = @ \cup {<<q, req, p, "mail", PosIn(s, p, q)>>}]
(* The reply of a step to a caller on another node (async_signals: :all: to *)
(* any other process, unless nobody would get it): a message on its way   *)
(* (gen:reply/2 is a send, which makes the link when there is none). The   *)
(* places that put a reply into a mailbox leave these out: a reply of      *)
(* handle_call/3, the reply of {stop, Reason, Reply, State} (after         *)
(* terminate/2 when there is one), GenServer.reply/2.                      *)
(*   The reply behind terminate/2 goes out however terminate/2 ends, as    *)
(* TermExit has it for a caller of the same node: gen_server sends it in   *)
(* the `after` of its call of terminate, so also when the callback raised, *)
(* by itself or in a call of the kernel (a send to a name nobody has, a    *)
(* call to a server that is gone, step 131). Not when the process is       *)
(* ended there with no exception: its own exit signal (DoExit).            *)
FarReplies(p, o, ctx) ==
  LET v == IF o.tag = "ret" THEN o.val
           ELSE IF o.tag = "exit" /\ "class" \in DOMAIN o /\ o.class = TAtom("throw")
                   /\ o.reason # IntOverflow /\ ~IsUnsupported(o.reason) THEN o.raw
           ELSE NoneT
      one(to, ref, val) == IF Remote(p, to) \/ (GlaLater(p, to) /\ ReplyLive(to, ref)) THEN {<<to, [k |-> "reply", ref |-> ref, val |-> val]>>} ELSE {}
  IN  IF ctx.k = "call" /\ v # NoneT
      THEN LET to == ReplyDest(ctx.from, ctx.ref)
           IN  IF IsTagged(v, 3, "reply") \/ (IsTagged(v, 4, "reply") /\ ExtraOk(Elem(v, 4)))
               THEN one(to, ctx.ref, Elem(v, 2))
               ELSE IF IsTagged(v, 4, "stop") /\ ~HasTerm(p) THEN one(to, ctx.ref, Elem(v, 3))
               ELSE {}
      ELSE IF ctx.k = "term" /\ "rep" \in DOMAIN ctx /\ ~status'[p].alive
              /\ ~(o.tag = "exit" /\ "class" \notin DOMAIN o)
              /\ ~(o.tag = "sys" /\ SysCall(p, o.op, o.args, mbox, o.loc).kind = "exit")
      THEN one(ctx.rep.to, ctx.rep.ref, ctx.rep.val)
      ELSE IF o.tag = "reply" /\ IsTup(o.from, 2) /\ IsPid(Elem(o.from, 1)) /\ IsTag(Elem(o.from, 2))
      THEN LET tag == Elem(o.from, 2)
               \* (to the process the alias is of, whether or not it is still
               \* one: the reply goes out, and is dropped where it arrives)
               q == IF UserAlias(TagRef(tag)) THEN ReplyAlias(tag)[1] ELSE ResAt(p, Elem(o.from, 1))
           IN  IF q = NoProc THEN {} ELSE one(q, TagRef(tag), o.val)
      ELSE IF ~GlaMailTravels THEN {}
      \* (a tag of the program's own: the message {Tag, Reply})
      ELSE IF o.tag = "reply" /\ IsTup(o.from, 2) /\ IsPid(Elem(o.from, 1))
      THEN LET q == ResAt(p, Elem(o.from, 1))
           IN  IF GlaAway(p, q) /\ Alive(q) THEN {<<q, Info(TTup(<<Elem(o.from, 2), o.val>>))>>} ELSE {}
      \* (a GenServer that has started tells the process that waits for it)
      ELSE IF ctx.k = "init" /\ "starter" \in DOMAIN ctx /\ v # NoneT
              /\ (IsTagged(v, 2, "ok") \/ (IsTagged(v, 3, "ok") /\ ExtraOk(Elem(v, 3))))
      THEN one(ctx.starter, ctx.sref, TTup(<<TAtom("ok"), TPid(p)>>))
      ELSE {}
FarReplied(p, o, ctx, s) ==
  LET reps == FarReplies(p, o, ctx)
  IN  IF reps = {} THEN s
      ELSE LET x == CHOOSE y \in reps : TRUE
           IN  IF Apart(p, NodeAt(x[1])) THEN s
               ELSE [Dial(s, NodeAt(p), NodeAt(x[1])) EXCEPT
                       !.doomed = @ \cup {<<x[1], x[2], p, "mail", PosIn(s, p, x[1])>>}]

\* async_signals: :all: the messages of ets:give_away/3 in a step (h.out).
\* They were sent before what the step ends with, whose entries (those of s
\* that sys does not have) move up behind them.
GlaGave(s, p, gla_out) ==
  LET gla_n(q)  == Cardinality({i \in 1..Len(gla_out) : gla_out[i][1] = q})
      gla_at(q) == PosIn(sys, p, q)
  IN  [s EXCEPT !.doomed =
         {IF d[3] = p /\ gla_n(d[1]) > 0 /\ d[5] >= gla_at(d[1]) THEN [d EXCEPT ![5] = @ + gla_n(d[1])] ELSE d : d \in @}
         \cup {<<gla_out[i][1], Info(gla_out[i][2]), p, "mail",
                gla_at(gla_out[i][1]) + Cardinality({j \in 1..(i - 1) : gla_out[j][1] = gla_out[i][1]})>> :
                  i \in {i \in 1..Len(gla_out) : Alive(gla_out[i][1])}}]

SettledCall(p, o, mb, gla_call) ==
  IF gla_call = <<>> THEN SysCall(p, o.op, o.args, mb, o.loc) ELSE gla_call

ApplyOutcome(p, o, mb, ctx, lst, gla_call) ==
  CASE o.tag = "unsupported" -> Halt(<<"unsupported", o.id>>, lst)
    [] o.tag = "exit" ->
         IF o.reason = IntOverflow
         THEN Halt(<<"overflow", "integer", p>>, lst)
         ELSE IF IsUnsupported(o.reason)   \* raised inside a function or closure
         \* (the number of a text, or the text: GlaViaText)
         THEN Halt(<<"unsupported", IF IsAtom(Elem(o.reason, 2)) THEN Elem(o.reason, 2).a
                                    ELSE IntOf(Elem(o.reason, 2))>>, lst)
         \* gen_server and gen_statem take a value thrown by a callback as
         \* its return value
         ELSE IF "class" \in DOMAIN o /\ o.class = TAtom("throw")
                 /\ ctx.k \in ServerKinds \cup {"init", "term", "statem", "sminit"} /\ ~GlaViaPhase(ctx)
         THEN Return(p, o.raw, mb, ctx, lst)
         ELSE IF "class" \in DOMAIN o THEN DieA(p, o.reason, RawReason(o.raw), mb, ctx, lst)
         ELSE DoExit(p, o.reason, mb, lst)
    [] o.tag = "ret" -> Return(p, o.val, mb, ctx, lst)
    [] o.tag = "yield" -> Local(p, mb, Continue(o, ctx), st[p], lst)
    [] o.tag = "choose" ->
         \* One successor per option. The continuation reads the chosen
         \* value from the field gla_choice of its environment.
         IF ~IsList(o.opts) \/ o.opts.l = <<>>
         THEN Raise(p, o, TAtom("error"), TAtom("badarg"), mb, ctx, lst)
         ELSE \E i \in 1..Len(o.opts.l) :
                Local(p, mb,
                      [pc |-> o.k, wait |-> NoWait, ctx |-> ctx,
                       env |-> [x \in DOMAIN o.env \cup {"gla_choice"} |->
                                  IF x = "gla_choice" THEN o.opts.l[i] ELSE o.env[x]]],
                      st[p], [lst EXCEPT !.out = <<"chose", o.opts.l[i]>>])
    [] o.tag = "sys" ->
         \* The continuation reads the call's value from gla_choice.
         \* Bind the result once. A LET here can repeat the call for
         \* every field read while TLC constructs the successor.
         \E r \in {SettledCall(p, o, mb, gla_call)} :
             IF r.kind = "gn_wait"
             THEN Local(p, mb, [pc |-> o.k, env |-> o.env, ctx |-> ctx,
                                wait |-> [w |-> TRUE, gn |-> o.op, args |-> o.args, loc |-> o.loc]], st[p], lst)
             ELSE IF r.kind = "unsup" THEN Halt(<<"unsupported", r.text>>, lst)
             ELSE IF r.kind = "intover" THEN Halt(<<"overflow", "integer", p>>, lst)
             ELSE IF r.kind = "exit" THEN DoExit(p, r.reason, mb, lst)
             ELSE IF r.kind = "raise" THEN Raise(p, o, r.class, r.reason, mb, ctx, lst)
             \* no spare process is left for the one to start
             ELSE IF r.kind = "full" THEN Halt(<<"overflow", "spawn", p>>, lst)
             ELSE IF r.over # <<>> THEN Halt(<<"overflow", "mailbox", r.over[1]>>, lst)
             ELSE LET mine == IF r.hold     \* waits for the started process (StartDone)
                              THEN [pc |-> o.k, env |-> o.env, ctx |-> ctx,
                                    wait |-> [w |-> TRUE, start |-> <<p, refc[p]>>, to |-> r.born,
                                              stmo |-> IsInt(r.val),
                                              at |-> IF IsInt(r.val) THEN sys.now + r.val.i ELSE 0]]
                              ELSE [pc |-> o.k, wait |-> NoWait, ctx |-> ctx,
                                    env |-> [x \in DOMAIN o.env \cup {"gla_choice"} |->
                                               IF x = "gla_choice" THEN r.val ELSE o.env[x]]]
                  IN
                  /\ mbox'  = r.mb
                  /\ refc'  = [refc EXCEPT ![p] = @ + r.refs]
                  \* a process the call started is there from now on
                  /\ frame' = IF r.born = NoProc THEN [frame EXCEPT ![p] = mine]
                              ELSE [frame EXCEPT ![p] = mine, ![r.born] = r.bfr]
                  /\ status' = IF r.born = NoProc THEN status
                               ELSE [status EXCEPT ![r.born] = [alive |-> TRUE]]
                  /\ last'  = IF r.born = NoProc THEN lst
                              ELSE [lst EXCEPT !.out = <<"spawn", r.born, o.args[Len(o.args)]>>]
                  /\ UNCHANGED <<st, result, halt>>
    [] o.tag = "recv" ->     \* block in a receive; Recv continues it
         \* (at: with the clock, when the `after` time has come)
         Local(p, [mb EXCEPT ![p] = AliasSeen(@)],
                  [pc |-> o.k, env |-> o.env, ctx |-> ctx,
                       wait |-> [w |-> TRUE, after |-> o.after,
                                 at |-> IF IsInt(o.after) THEN sys.now + o.after.i ELSE 0]],
               st[p], lst)
    [] o.tag = "call" ->
         LET q   == ServerAt(p, o.to)
             far == FarTarget(p, o.to) # NoneT
             ref == <<p, refc[p]>>
             why(r) == TTup(<<r, o.mfa>>)     \* the exit reason of a failed call
             \* gen_statem: {clean_timeout, T} and {dirty_timeout, T}
             sm  == IsTup(o.mfa, 3) /\ Elem(o.mfa, 1) = TAtom("gen_statem")
             tmo == IF sm /\ IsTup(o.tmo, 2) /\ Elem(o.tmo, 1) \in {TAtom("clean_timeout"), TAtom("dirty_timeout")}
                    THEN Elem(o.tmo, 2) ELSE o.tmo
             ex  == IsTup(o.mfa, 3) /\ Elem(o.mfa, 1) = TAtom("Elixir.GenServer")
         IN  \* (GenServer.call/3 has a guard for its timeout, and whereis/1
             \* a clause for each kind of name and no other)
             IF ex /\ (~(tmo = TAtom("infinity") \/ (IsInt(tmo) /\ tmo.i >= 0))
                       \/ ~GlaServerRef(o.to))
             THEN Raise(p, o, TAtom("error"), TAtom("function_clause"), mb, ctx, lst)
             ELSE IF ~(tmo = TAtom("infinity") \/ (IsInt(tmo) /\ tmo.i >= 0))
             THEN Halt(<<"unsupported", "a call with a timeout that is neither a time nor infinity">>, lst)
             \* (gen_server:call/2,3 makes an exit of an error, gen_statem does not)
             ELSE IF GlaGenBad(p, o.to) = "nodedown"
             THEN Raise(p, o, TAtom("exit"), why(TTup(<<TAtom("nodedown"), Elem(o.to, 2)>>)), mb, ctx, lst)
             ELSE IF GlaGenBad(p, o.to) # ""
             THEN LET gla_bad == TAtom(GlaGenBad(p, o.to))
                  IN IF sm THEN Raise(p, o, TAtom("error"), gla_bad, mb, ctx, lst)
                     ELSE Raise(p, o, TAtom("exit"), why(TTup(<<gla_bad, Nil>>)), mb, ctx, lst)
             \* To another node (gen_statem:call is gen:call as well): the monitor and the request go out (FarCall,
             \* in Apply) and the caller waits. Nothing is known here of the
             \* server: a server that is gone is a DOWN message later.
             ELSE IF far
             THEN /\ mbox'  = mb
                  /\ refc'  = [refc EXCEPT ![p] = @ + 1]
                  /\ frame' = [frame EXCEPT ![p] =
                                 [pc |-> o.k, env |-> o.env, ctx |-> ctx,
                                  wait |-> [w |-> TRUE, ref |-> ref, to |-> q,
                                            tmo |-> IsInt(tmo), mfa |-> o.mfa,
                                            at |-> IF IsInt(tmo) THEN sys.now + tmo.i
                                                   ELSE 0,
                                            far |-> FarNode(p, o.to)]]]
                  /\ last'  = lst
                  /\ UNCHANGED <<status, st, result, halt>>
             ELSE IF GlaViaOther(o.to) THEN Halt(<<"unsupported", GlaViaText(o.to, "whereis_name/1", "a call")>>, lst)
             \* (a via name of a registry that is not there: ArgumentError)
             ELSE IF ViaBad(o.to, RgkView, {x \in Procs : Alive(x)})
             THEN Raise(p, o, TAtom("error"), TAtom("badarg"), mb, ctx, lst)
             ELSE IF GlaNowhere(o.to) THEN Raise(p, o, TAtom("exit"), why(TTup(<<TAtom("nodedown"), Elem(o.to, 2)>>)), mb, ctx, lst)
             ELSE IF q = NoProc THEN Raise(p, o, TAtom("exit"), why(TAtom("noproc")), mb, ctx, lst)
             ELSE IF q = p THEN Raise(p, o, TAtom("exit"), why(TAtom("calling_self")), mb, ctx, lst)
             ELSE IF ~Alive(q) THEN Raise(p, o, TAtom("exit"), why(TAtom("noproc")), mb, ctx, lst)
             ELSE IF ~GlaMailTravels /\ Len(mb[q]) >= MaxMailbox
             THEN Halt(<<"overflow", "mailbox", q>>, lst)
             \* (async_signals: :all: the request goes on its way, GlaAsked)
             ELSE /\ mbox'  = IF GlaMailTravels THEN mb ELSE [mb EXCEPT ![q] =
                                 Append(@, [k |-> "call", from |-> p,
                                            ref |-> ref, req |-> o.req])]
                  /\ refc'  = [refc EXCEPT ![p] = @ + 1]
                  /\ frame' = [frame EXCEPT ![p] =
                                 [pc |-> o.k, env |-> o.env, ctx |-> ctx,
                                  wait |-> [w |-> TRUE, ref |-> ref, to |-> q,
                                            tmo |-> IsInt(tmo), mfa |-> o.mfa,
                                            at |-> IF IsInt(tmo) THEN sys.now + tmo.i
                                                   ELSE 0]]]
                  /\ last'  = lst
                  /\ UNCHANGED <<status, st, result, halt>>
    [] o.tag = "cast" /\ ~GlaCastDest(o.to) ->
         Raise(p, o, TAtom("error"), TAtom("function_clause"), mb, ctx, lst)
    [] GlaNoLink(p, o) ->
         Local(p, mb, [Continue(o, ctx) EXCEPT !.env.gla_choice = TAtom("noconnect")], st[p], lst)
    [] ~GlaNoLink(p, o) /\ WaitMail(p, o) ->
         IF Cardinality(Between(p, MailTo(p, o))) > MaxMailbox THEN Halt(<<"overflow", "mailbox", MailTo(p, o)>>, lst)
         ELSE Local(p, mb, Continue(o, ctx), st[p], lst)
    [] o.tag = "cast" /\ GlaCastDest(o.to) /\ ~WaitMail(p, o) ->
         IF GlaViaOther(o.to) THEN Halt(<<"unsupported", GlaViaText(o.to, "send/2", "a cast")>>, lst)
         \* (a via name of a registry that is not there: cast catches it)
         ELSE IF ViaBad(o.to, RgkView, {x \in Procs : Alive(x)})
         THEN Local(p, mb, Continue(o, ctx), st[p], lst)
         ELSE SendOrDrop(p, ServerAt(p, o.to), [k |-> "cast", req |-> o.req],
                         mb, Continue(o, ctx), lst)
    [] o.tag = "send" /\ ~GlaNoLink(p, o) /\ ~WaitMail(p, o) ->
         \* send/2 raises badarg for a name that is not registered (a dead
         \* process's name is gone too) and for anything that is not a pid
         \* or a name. A dead pid is fine: the message is dropped.
         LET q == IF IsRef(o.to) THEN AliasOf(RefOf(o.to)) ELSE ResAt(p, o.to)
         IN  IF IsIoLeader(o.to)
             THEN Halt(<<"unsupported", "a message to the group leader the run starts with (an I/O request): it is not a process of the model">>, lst)
             \* (to a node that is not there: lost)
             ELSE IF GlaNowhere(o.to) THEN Local(p, mb, Continue(o, ctx), st[p], lst)
             \* (the send of gen:reply/2 is inside a catch)
             ELSE IF "gla_soft" \in DOMAIN o /\ (q = NoProc \/ ~Alive(q)) THEN Local(p, mb, Continue(o, ctx), st[p], lst)
             ELSE IF ~IsPid(o.to) /\ ~IsAtom(LocalName(o.to)) /\ ~IsRef(o.to)
             THEN Raise(p, o, TAtom("error"), TAtom("badarg"), mb, ctx, lst)
             ELSE IF IsAtom(o.to) /\ (q = NoProc \/ ~Alive(q))
             THEN Raise(p, o, TAtom("error"), TAtom("badarg"), mb, ctx, lst)
             \* (sent through an alias: the message says which, see AliasDrop)
             ELSE SendOrDrop(p, q, IF IsRef(o.to)
                                   THEN [k |-> "info", msg |-> o.msg, al |-> RefOf(o.to)]
                                   ELSE [k |-> "info", msg |-> o.msg],
                             mb, Continue(o, ctx), lst)
    [] o.tag = "reply" ->   \* GenServer.reply(from, value), from = {pid, ref}
         IF IsTup(o.from, 2) /\ IsPid(Elem(o.from, 1)) /\ IsTag(Elem(o.from, 2))
         THEN LET tag == Elem(o.from, 2)
                  q == IF UserAlias(TagRef(tag)) THEN AliasOf(ReplyAlias(tag)) ELSE ResAt(p, Elem(o.from, 1))
              IN  SendOrDrop(p, IF q # NoProc /\ ~GlaAway(p, q) /\ ReplyLive(q, TagRef(Elem(o.from, 2)))
                                THEN q ELSE NoProc,
                             [k |-> "reply", ref |-> TagRef(Elem(o.from, 2)), val |-> o.val],
                             mb, Continue(o, ctx), lst)
         \* (a tag of the program's own: the message {Tag, Reply})
         ELSE IF IsTup(o.from, 2) /\ IsPid(Elem(o.from, 1))
         THEN SendOrDrop(p, IF GlaMailTravels /\ GlaAway(p, ResAt(p, Elem(o.from, 1))) THEN NoProc ELSE ResAt(p, Elem(o.from, 1)),
                         Info(TTup(<<Elem(o.from, 2), o.val>>)),
                         mb, Continue(o, ctx), lst)
         ELSE Raise(p, o, TAtom("error"), TAtom("function_clause"), mb, ctx, lst)

(* What a step sees of the heaps: the process's own tables, and the NAMES   *)
(* of the named tables of the other processes. Their contents are not      *)
(* visible, so using one stops the check as unsupported; creating a table  *)
(* under a name that is taken fails as it does on the BEAM.                *)
(* A step sees every table; each records its owner and who may use it.    *)
(* h.out collects messages the step sends besides its final effect (the    *)
(* transfer message of ets:give_away), h.alive is who is alive.            *)
NoTables == heap = EmptyHeaps \/ (\A q \in Procs : DOMAIN heap[q].tabs = {})
HeapOf(p) ==
  [next |-> heap[p].next,
   pd   |-> heap[p].pd,           \* the process dictionary
   now  |-> sys.now,              \* what monotonic_time reads
   mod  |-> DynMod(p),            \* of a GenServer started during the run
   site |-> NodeAt(p), sites |-> sys.place, connected |-> FullyLinked(sys),
   gn |-> {<<e.name, e.pid>> : e \in {row \in GnLocal(p) : Remote(p, row.pid) \/ Alive(row.pid)}},
   reg  |-> {e \in sys.reg : NodeAt(e[2]) = NodeAt(p)},              \* names registered during the run
   rg   |-> RgView,               \* entries of registries
   rgk  |-> RgkView,              \* the registries
   links |-> LinkedTo(p),                            \* what process_info(self(), links) reads
   trap  |-> p \in sys.trap,                         \* ... and process_info(self(), trap_exit)
   tabs |-> IF NoTables THEN <<>>
            ELSE IF GlaNodes = {} THEN AllTabs
            ELSE LET peers == {q \in Procs : NodeAt(q) = NodeAt(p)}
                     ids == UNION {DOMAIN heap[q].tabs : q \in peers}
                 IN [t \in ids |-> heap[CHOOSE q \in peers : t \in DOMAIN heap[q].tabs].tabs[t]],
   out |-> <<>>,
   uses |-> 0,          \* uses of tables other processes can see, in this step
   alive |-> {q \in Procs : Alive(q)}]
(* The order in which a process got its tables: ERTS hands them over in     *)
(* that order when it ends (Bury). A table a process made has it in its    *)
(* id, <<process, n>>. One it was given (give_away, an heir) has the field *)
(* gla_got, <<n, k>>: the k-th it got after it had made its table n.       *)
GlaTabKey(tab) == IF "gla_got" \in DOMAIN tab THEN tab.gla_got ELSE <<tab.id.e[2], 0>>
GlaKeyLess(a, b) == a[1] < b[1] \/ (a[1] = b[1] /\ a[2] < b[2])
\* (q: who gets the table, the i-th one of this step)
GlaGotTab(q, tab, i) ==
  LET n    == heap[q].next - 1
      tabs == heap[q].tabs
      ks   == {tabs[t].gla_got[2] : t \in {t \in DOMAIN tabs : "gla_got" \in DOMAIN tabs[t] /\ tabs[t].gla_got[1] = n}}
      last_k == IF ks = {} THEN 0 ELSE CHOOSE k \in ks : \A l \in ks : l <= k
  IN  [x \in DOMAIN tab \cup {"gla_got"} |-> IF x = "gla_got" THEN <<n, last_k + i>> ELSE tab[x]]
\* the tables that a step gave to q, in their order (h.out: their messages)
GlaGiven(q, h, t) ==
  \E i \in 1..Len(h.out) : h.out[i][1] = q /\ Elem(h.out[i][2], 2) = t /\ h.tabs[t].owner = q
GlaGivenAt(h, t) == CHOOSE i \in 1..Len(h.out) : Elem(h.out[i][2], 2) = t
                                                  /\ \A j \in 1..Len(h.out) : Elem(h.out[j][2], 2) = t => j <= i
(* After the step every table is filed under its owner again. *)
Filed(p, h) ==
  \* With no tables before or after, only p's dictionary and next
  \* table id can change. A step can create and delete its own table.
  IF DOMAIN h.tabs = {} /\ NoTables
  THEN IF h.next = heap[p].next /\ h.pd = <<>> /\ heap[p].pd = <<>> THEN heap
       ELSE [heap EXCEPT ![p].next = h.next, ![p].pd = h.pd]
  ELSE [q \in Procs |->
          [next |-> IF q = p THEN h.next ELSE heap[q].next,
           pd   |-> IF q = p THEN h.pd ELSE heap[q].pd,
           tabs |-> IF Remote(p, q) THEN heap[q].tabs
                    ELSE [t \in {t \in DOMAIN h.tabs : h.tabs[t].owner = q} |->
                            IF h.out # <<>> /\ q # p /\ GlaGiven(q, h, t) THEN GlaGotTab(q, h.tabs[t], GlaGivenAt(h, t)) ELSE h.tabs[t]]]]

\* rows a call of the kernel's own puts into tables (SysOk, ins)
RECURSIVE HeapIns(_, _)
HeapIns(hp, ins) ==
  IF ins = <<>> THEN hp
  ELSE LET t == Head(ins)[1]
           q == CHOOSE x \in Procs : t \in DOMAIN hp[x].tabs
       IN  HeapIns([hp EXCEPT ![q].tabs[t] = InsertOne(@, Head(ins)[2])], Tail(ins))

(* The heap the step left behind becomes the process's heap. A process    *)
(* that died loses its tables.                                             *)
(* For the runner: one step used shared tables more than once, or gave a   *)
(* table away and did something else that others can see. On the BEAM      *)
(* other processes can run in between; here they cannot (code inside a     *)
(* closure or the protected part of a try is not cut into steps).          *)
BatchProbe(o) ==
  ("h" \in DOMAIN o /\ (o.h.uses > 1 \/ (o.h.out # <<>> /\ o.tag # "yield")))
    => (TLCGet(2) \/ (PrintT("GLA_ETS_BATCH") /\ TLCSet(2, TRUE)))
(* Steps of one node taken together (GlaNodeSteps; node_steps: :together). *)
(*                                                                         *)
(* A step ends where a table that other processes can see was used, so     *)
(* that they can run in between. The tables of a node are read and written *)
(* by the processes of that node only (HeapOf), so between two such uses   *)
(* of p only a process of p's node can tell what p has done so far. Where  *)
(* none of them can take a step before p has gone on, the uses are one     *)
(* step: GlaAlone(p).                                                      *)
(*                                                                         *)
(* GlaAsleep(q): q takes no step while p can take one, whatever the other  *)
(* nodes and the kernel do meanwhile. It is dead or not started; or has    *)
(* returned; or waits in a receive that takes no message (GlaSleepSegs: a  *)
(* sleep) for a time that has not come, which under the quiet clock comes  *)
(* only when nobody can take a step; or waits for a process of its own     *)
(* node to finish its init/1 (the answer is sent by that process, the      *)
(* timeout is a time again). A process in any other receive, and a server  *)
(* that is idle, can be sent a message by another node at any moment: with *)
(* one of those on the node no step is taken together.                     *)
(*                                                                         *)
(* GlaAlone(p) also needs: no clock, or the quiet one (monotonic_time is   *)
(* read from the heap, and a sleep ends by the clock); no exit signal on   *)
(* its way to a process of the node; no alias of a process of the node.    *)
(* GlaNodeStepsOk (an invariant, checked in every state) needs: no :global *)
(* name, lock or write, no link between processes of two nodes (sys.flk,   *)
(* which GlaNodeLinksOk looks at, step 128), and no exit signal from one   *)
(* node to another (that of a link, "farexit", step 124, or the            *)
(* noconnection or noproc of one, and that of Process.exit/2, "exit", step *)
(* 128, can END a process that does not trap exits, and no step x below    *)
(* does that), and no node that stops or has stopped. Then nothing ends a  *)
(* process of the node between two uses, and nothing another node does     *)
(* changes what p reads there: the runner takes a                          *)
(* violation of either as "not for this scenario" and checks again         *)
(* with the steps apart. (Until the first global name or such link in a    *)
(* run the steps taken together were sound, so a run that has one is found *)
(* to have one.)                                                           *)
(*                                                                         *)
(* Why the same runs are there. Write a step of p with the steps apart as  *)
(* H L1 .. Lk E: H is how it begins (it takes a message, or goes on after  *)
(* a call of the kernel), L1 .. Lk are the stretches between uses of       *)
(* tables, E is what the last one ends with (a send, a return, a wait, a   *)
(* call of the kernel). Settle makes them one step where GlaAlone holds at *)
(* the start: the state does not change inside a step, so it holds for     *)
(* every Li. With GlaAlone, every step x that can happen between H and E   *)
(* in the model with the steps apart is a step of another node or of the   *)
(* kernel, and it commutes with H and with every Li: x does not read or    *)
(* write the node's tables, p's frame or p's dictionary; an Li reads, of   *)
(* what x can change, nothing (the processes that are alive and the names, *)
(* which pure code reads, it reads for its own node; the clock stands      *)
(* still); H takes the head of p's mailbox or the first message a receive  *)
(* accepts, which a message put behind it does not change. So x can be     *)
(* moved to before H, and a run with x in between has the same steps in    *)
(* the same order for every process, and the same state at the end, as a   *)
(* run that is here. Two things are not a commutation. A stop of p's node  *)
(* between H and E is not the stop before H: a server is left with the     *)
(* state of its last return, which a law reads after the stop, and that    *)
(* differs (found by a server that says so to another node and returns:    *)
(* test/step105_node_steps_test.exs). So GlaNodeStepsOk has no stop of a   *)
(* node, and a scenario with one is checked with the steps apart. And      *)
(* a message that fills p's mailbox to the bound before H where there was  *)
(* room after it stops the check as inconclusive (that run is one of the   *)
(* model with the steps apart too).                                        *)
(*                                                                         *)
(* A signal that is looked up when it arrives (step 119: to {name, node};  *)
(* steps 120 and 129: a monitor of any pid of another node) is             *)
(* such an x in each of its steps, and GlaNodeStepsOk has no conjunct for  *)
(* it (steps 119 to 122 had one, and every such scenario was checked with  *)
(* the steps apart). What each reads and writes:                           *)
(*   - The step that makes the entry of seven elements is the end E of its *)
(*     sender's step (a send, a cast, a monitor; never an H or an Li, and  *)
(*     none of GlaLocalOps). It reads, of the node the signal goes to, the *)
(*     names and who is alive (NameCarrier) and sys.place (FarPid), and of *)
(*     sys.doomed what its sender has on its way (PosIn, `before`); it     *)
(*     writes sys.doomed.                                                  *)
(*   - ReapNamed reads sys.doomed and sys.connecting (may it arrive:       *)
(*     Between, d[7], NotBefore), the names of the node it arrives at and  *)
(*     who is alive there (ResAt), and how long the receiver's mailbox is; *)
(*     it writes the end of that mailbox, sys.mons and sys.doomed (Passed, *)
(*     the answer of six elements).                                        *)
(*   - Reap of the answer of six elements is Reap of a DOWN message of     *)
(*     five (one that a link that went left is there with the steps        *)
(*     together since step 105): it reads sys.doomed and the mailbox's     *)
(*     length, and writes the end of the mailbox of the process that asked *)
(*     and sys.doomed (and sys.als, where that process has an alias: then  *)
(*     GlaAlone holds for nobody of its node).                             *)
(* An H or an Li of p writes p's frame, dictionary and state, the tables   *)
(* of p's node, and takes one message out of p's mailbox. It writes no     *)
(* name and no life (sys.reg and status are written where a step ends: by  *)
(* register, unregister, a start, an exit, an init/1 that fails; and by    *)
(* the kernel's Reap and Bury), nothing of sys.doomed, sys.mons,           *)
(* sys.connecting or sys.place, and it reads none of what the three steps  *)
(* write but its own mailbox, of which H takes the head or the first       *)
(* message a receive accepts. So each of the three commutes with H and     *)
(* with every Li as a message that arrives does: the name is looked up in  *)
(* the same names before H and between two Li, and the carrier is chosen   *)
(* from the same names. The mailbox's bound is as above (ReapNamed stops   *)
(* the check as Reap does). Nor does one of them wake a process that       *)
(* GlaAsleep says is asleep (it ends nobody, a sleep takes no message, and *)
(* a monitor is an entry of sys.mons), so GlaAlone(p) goes on holding      *)
(* while p is between H and E. The same holds for a step that goes first   *)
(* (GlaKind, below): what its end writes (GlaLocalOps, the start of a      *)
(* sleep, a return with noreply) is none of names, lives, mailboxes,       *)
(* sys.doomed and sys.mons; whereis reads the names, which none of the     *)
(* three writes; and none of the three reads a frame (GlaDozes).           *)
(* (test/step123_named_together_test.exs compares the ends of runs, steps  *)
(* apart and together; docs/STEP41.md, step 123, has the counts.)          *)
(*                                                                         *)
(* The news of a death on another node (FarNews, step 124) without         *)
(* async_signals. Its steps are such an x too:                             *)
(*   - Bury of a process r of another node reads r's status, heap, tables, *)
(*     links and monitors, who is alive of those that watch it, and        *)
(*     sys.doomed (nothing inside a node may be on its way); of p's node   *)
(*     it writes nothing any more: the DOWN message that it put into a     *)
(*     mailbox of p's node is an entry of sys.doomed now. Since step 126   *)
(*     it happens with messages and requests on their way between nodes    *)
(*     too, and takes those for r out of sys.doomed (WithoutFor), those of *)
(*     p's node among them: p's code does not read them, and only the end  *)
(*     of a step of p (a send) looks at the places of what p has sent.     *)
(*   - Reap of that DOWN is Reap of a DOWN of five elements, as above: the *)
(*     end of a mailbox, sys.doomed, and sys.als where GlaAlone is false.  *)
(*   - Disconnect, a step of a process of another node, rewrites entries   *)
(*     of sys.doomed (FarCut), and nobody's code reads those. (NodeDown:   *)
(*     GlaNodeStepsOk has none.)                                           *)
(*   - Reap of a message sent through an alias asks whether the alias is   *)
(*     still there (step 126): only a step of the process whose alias it   *)
(*     is, or a DOWN message to it, ends one, where a step ends.           *)
(*   - demonitor is the end of a step (none of GlaLocalOps); that it takes *)
(*     a DOWN message off its way is a write of sys.doomed there. The same *)
(*     of a call that returns or gives up (and a call to another node      *)
(*     fails GlaNodeStepsOk).                                              *)
(* An H or an Li writes none of what these read (a process's links, its    *)
(* monitors, its status and sys.doomed are written where a step ends), and *)
(* news on its way holds back no step of a process: Calm and MailboxReady  *)
(* do not look at it. What does wait for it, the end of a run and          *)
(* the clock (:quiet, GlaTimePasses), waited for messages                  *)
(* in the same way, and no H, Li or step that goes first                   *)
(* writes sys.doomed but for a send to another node (GlaFarSend, which has *)
(* an argument of its own: GlaFarSteps).                                   *)
(*   - The exit signal of a link ("farexit") is not such an x: it can end  *)
(*     a process of p's node between H and E. It is made by Bury, for a    *)
(*     half of a link between two nodes (sys.flk), by ReapLink (noproc),   *)
(*     by Disconnect and NodeDown (noconnection), or by link itself (no    *)
(*     link between the nodes), and only link, never a step that goes      *)
(*     first, gives the first half (no link is there at the start). So     *)
(*     every run with a farexit has an earlier state with such a half, or  *)
(*     begins to have one in the state that link leads to, and fails       *)
(*     GlaNodeLinksOk there. The exit signal of Process.exit/2 ("exit") is *)
(*     made by that call only, which never goes first, and the state it    *)
(*     leads to fails GlaNodeStepsOk (it names the kind, and so does       *)
(*     GlaAlone). What was taken together up to that state was sound.      *)
(*                                                                         *)
(* What is not visited: the states in which p is between two uses. They    *)
(* differ from a state that is visited in p's frame, the node's tables,    *)
(* and in that H has happened and E has not. So what is read from the end  *)
(* of a run (finally:, observe:, the checks by name, a deadlock), a crash  *)
(* and a wait cycle (which stay) are found as before; a function or a      *)
(* predicate of every state (invariants:, props:, refines:) could tell,    *)
(* and with one the runner leaves the steps apart. It does so too with     *)
(* async_signals, a clock that is not quiet, lifecycle, replay:.           *)
GlaSameNode(p, q) == sys.place[p] = sys.place[q]
GlaAsleep(q) ==
  \/ ~Alive(q)
  \/ frame[q].pc = "done"
  \/ /\ Receiving(q) /\ frame[q].pc \in GlaSleepSegs
     /\ \/ frame[q].wait.after = TAtom("infinity")
        \/ GlaClock /\ GlaClockQuiet /\ IsInt(frame[q].wait.after) /\ frame[q].wait.at > sys.now
  \/ /\ Starting(q) /\ StartIdx(q) = 0
     /\ Alive(frame[q].wait.to) /\ GlaSameNode(q, frame[q].wait.to)
     /\ \/ ~frame[q].wait.stmo
        \/ sys.ctmo >= MaxCallTimeouts
        \/ GlaClock /\ GlaClockQuiet /\ frame[q].wait.at > sys.now
GlaAlone(p) ==
  /\ GlaNodeSteps /\ p \in DOMAIN sys.place
  /\ ~GlaClock \/ GlaClockQuiet
  /\ \A q \in Procs \ {p} : GlaSameNode(p, q) => GlaAsleep(q)
  /\ \A d \in sys.doomed : (d[1] \in Procs /\ GlaSameNode(p, d[1])) => d[4] \notin {"link", "exit", "farexit", "cutexit"}
  /\ \A a \in sys.als : ~(a.ref[1] \in Procs /\ GlaSameNode(p, a.ref[1]))
GlaNodeStepsOk ==
  GlaNodeSteps =>
    \* On two nodes a nodedown only changes the name servers' lists.
    \* A waiting registrar can use the old list to reconnect (GnReach).
    \* On three nodes even empty name servers can ask for another cut.
    /\ (~ManyNodes \/ ~GnChanging) /\ sys.gnReach = {}
    /\ sys.gn = {} /\ sys.gnWrites = {} /\ sys.gl = {} /\ sys.glCalls = {} /\ sys.gnResolver.worker = NoProc
    /\ \A q \in Procs : "gn" \in DOMAIN frame[q].wait => ~GnUse(frame[q].wait.gn, frame[q].wait.args)
    \* (a node that stops: what its servers are left with, which a law can
    \* read after the stop, depends on how far each had come, and a step
    \* taken before all others is one the stop can no longer come before)
    /\ sys.down = {} /\ \A q \in Procs : ~(NodeWait(q) /\ frame[q].wait.gn = "node_stop")
    \* (a call to another node: the caller waits for a reply or for the
    \* DOWN message of a monitor between nodes, whichever is first in its
    \* mailbox, and the argument for steps that go first has no part for
    \* that; every such call leaves the caller in this state)
    /\ \A q \in Procs : ~FarWait(q)
    \* A stop also waits for a reply or DOWN. Its request is on the
    \* wire for at least one state before the receiving server sees it.
    \* An erpc request can wake a new worker on another node.
    /\ \A d \in sys.doomed : d[4] # "erpc" /\ (d[4] = "mail" => d[2].k # "stop")
    /\ \A d \in sys.doomed : (d[4] \in {"link", "exit", "farexit", "cutexit"} /\ d[1] \in Procs /\ d[3] \in Procs)
                                => sys.place[d[1]] = sys.place[d[3]]

(* What the step comes to once returns and raises have been taken through *)
(* the return frames: a return with a frame on the stack continues in that *)
(* frame's segment, in the same step; an exception continues in the        *)
(* nearest frame whose segment is inside a try. Frames the step pushed go  *)
(* on top first.                                                           *)
RECURSIVE Settle(_, _, _)
Settle(p, o, stk) ==
  LET pushed == IF "push" \in DOMAIN o THEN o.push ELSE <<>>
      \* (after a hibernate only the frames of the new call are left)
      s == IF "reset" \in DOMAIN o THEN SubSeq(pushed, 1, o.reset) ELSE pushed \o stk
      i == CatchIdx(s)
  IN  IF Len(s) > MaxStack THEN [o |-> o, stk |-> s]     \* over the bound: Apply stops
      ELSE IF o.tag = "ret" /\ s # <<>>
      THEN Settle(p, Via5(Step, p, s[1].k, s[1].env, o.val, o.h), Tail(s))
      \* A step that ends because a table may have been used, when none
      \* that another process can see was, and nothing was sent: what
      \* follows is the same step. (What the step did so far nobody else
      \* can tell from what it does next.)
      ELSE IF o.tag = "yield" /\ o.h.uses = 0 /\ o.h.out = <<>>
      THEN Settle(p, Via5(Step, p, o.k, o.env, TAtom("ok"), o.h), s)
      \* ... and when tables that others can see were used and nobody of
      \* the node can run before p goes on (see GlaAlone). The uses are
      \* counted from here again: BatchProbe is for uses that had no end
      \* of a step between them.
      ELSE IF o.tag = "yield" /\ o.h.out = <<>> /\ GlaAlone(p)
      THEN Settle(p, Via5(Step, p, o.k, o.env, TAtom("ok"), [o.h EXCEPT !.uses = 0]), s)
      \* A use of a table that others can see failed, and a frame further up
      \* catches the error: the handler is a step of its own (as in the
      \* compiler's propagate, for a try in the same function).
      ELSE IF o.tag = "exit" /\ "class" \in DOMAIN o /\ ~Uncatchable(o.raw) /\ i > 0
              /\ o.h.uses > 0 /\ o.h.out = <<>>
      THEN Settle(p, OYield(s[i].k, WithRaise(s[i].env, o.class, o.raw), o.h, o.loc),
                  SubSeq(s, i + 1, Len(s)))
      ELSE IF o.tag = "exit" /\ "class" \in DOMAIN o /\ ~Uncatchable(o.raw) /\ i > 0
      THEN Settle(p, Via5(Step, p, s[i].k, WithRaise(s[i].env, o.class, o.raw),
                          TAtom("ok"), o.h),
                  SubSeq(s, i + 1, Len(s)))
      ELSE [o |-> o, stk |-> s]

\* A failed start unregisters the name before the caller gets its answer.
FailedNamedInit(ctx, o) ==
  /\ ctx.k \in {"sminit", "init"} /\ "name" \in DOMAIN ctx
  /\ LET v == IF o.tag = "ret" THEN o.val ELSE IF o.tag = "exit" /\ "raw" \in DOMAIN o THEN o.raw ELSE NoneT
     IN v = TAtom("ignore") \/ IsTagged(v, 2, "stop") \/ IsTagged(v, 2, "error")

FailedVia(ctx, o) == FailedNamedInit(ctx, o) /\ ViaReg(ctx.name)

UnregisterVia(hp, p, via) ==
  LET reg == Elem(via, 1)
      key == Elem(via, 2)
      ks == {k \in SrcRgk : k.name = reg}
  IN IF ks = {} THEN hp
     ELSE LET k == CHOOSE k \in ks : TRUE
              q == k.owner
          IN [hp EXCEPT ![q].tabs[k.keys].objs = SelectSeq(@, LAMBDA o :
                            ~(Elem(o, 1) = key /\ Elem(Elem(o, 2), 1) = TPid(p))),
                        ![q].tabs[k.pids].objs = SelectSeq(@, LAMBDA o :
                            ~(Elem(o, 1) = TPid(p) /\ Elem(o, 2) = key))]

\* Queries involving another process follow signals already sent to it.
\* (p can take the step with the outcome o only then: GlaCanRun asks too.)
GlaInLine(p, o) ==
  IF o.tag = "sys" /\ o.op \in {"alive", "gla_info_name", "monitor", "link", "exit", "exit_signal", "stopreq"}
  THEN LET gla_dst == IF o.op = "monitor" THEN o.args[2] ELSE o.args[1]
           q == IF IsRef(gla_dst) THEN AliasOf(RefOf(gla_dst)) ELSE ResAt(p, gla_dst)
       IN \* (a monitor of a name or of a pid of another node is a
          \* signal behind those on their way)
          IF o.op = "monitor" /\ (FarName(p, gla_dst) \/ FarPid(p, gla_dst)) /\ NameCarrier(sys, p, gla_dst) # NoProc THEN TRUE
          \* (so are a stop request, Process.exit/2 and a link)
          ELSE IF o.op = "stopreq" /\ (FarPid(p, gla_dst) \/ FarName(p, gla_dst)) THEN TRUE
          ELSE IF o.op \in {"link", "exit", "exit_signal"} /\ q # NoProc /\ Remote(p, q) THEN TRUE
          ELSE (Between(p, q) = {} \/ (GlaAsyncSignals /\ o.op = "link")
                 \/ (o.op \notin {"alive", "gla_info_name"} /\ GlaOnlyMail(p, q)))
               /\ (o.op \notin {"alive", "gla_info_name", "monitor", "link"} \/ ~\E d \in sys.doomed : d[1] = q /\ d[4] = "link")
  \* (a call to another node is a signal after those on their way: it
  \* does not wait for them, and one link that goes can take them all)
  ELSE IF o.tag = "call" THEN FarTarget(p, o.to) # NoneT \/ Between(p, ServerAt(p, o.to)) = {} \/ GlaOnlyMail(p, ServerAt(p, o.to)) ELSE TRUE

\* the request of a call to a server of the same node, on its way
GlaAsked(p, o) ==
  IF ~GlaMailTravels THEN {}
  ELSE {Signal(p, ServerAt(p, o.to), [k |-> "call", from |-> p, ref |-> <<p, refc[p]>>, req |-> o.req], "mail")}

\* the mailboxes with what the step has sent before it ends
GlaMailed(o, mb) ==
  IF GlaMailTravels \/ "h" \notin DOMAIN o \/ o.h.out = <<>> THEN mb
  ELSE EnqSeq(mb, [i \in 1..Len(o.h.out) |-> <<o.h.out[i][1], Info(o.h.out[i][2])>>]).mb

ApplySettled(p, gla_s, mb, ctx0, lst0) ==
  \* recursion deeper than the bound stops the exploration (inconclusive)
  IF Len(gla_s.stk) > MaxStack
  \* The process frame still describes the beginning of this step. Only
  \* the settled stack has all the pending returns, including several
  \* pushed in one step. Record their segment keys without the environments.
  THEN /\ Halt(<<"overflow", "stack", p>>,
               [act |-> lst0.act, p |-> p, in |-> lst0.in, out |-> lst0.out, loc |-> lst0.loc,
                gla_stack |-> [gla_i \in 1..Len(gla_s.stk) |-> gla_s.stk[gla_i].k]])
       /\ UNCHANGED <<heap, sys>>
  ELSE
  \* These are used throughout the action. Bind their values once rather
  \* than rebuilding the context and trace record at each field lookup.
  \E o \in (IF gla_s.o.tag = "batch" THEN gla_s.o.options ELSE {gla_s.o}),
     ctx \in {WithStack(IF "gla_nameless" \in DOMAIN gla_s.o /\ "name" \in DOMAIN ctx0
                                      THEN [x \in DOMAIN ctx0 \ {"name"} |-> ctx0[x]] ELSE ctx0, gla_s.stk)} :
  \E lst \in {[lst0 EXCEPT !.out = Brief(o), !.loc = o.loc]} :
  /\ BatchProbe(o)
  /\ GlaInLine(p, o)
  \* The outcome, heap and system updates can share the same call only
  \* when they see the same mailbox. If the step sent a transfer message,
  \* keep the original evaluations: the outcome sees it, the others do not.
  \* (A read of a :pg group has one result for each order of the members.)
  /\ \E gla_ords \in {IF o.tag = "sys" /\ o.op \in {"pg_members", "pg_watch"} THEN PgReadOrders(p, o.op, o.args) ELSE {}} :
     \E gla_call \in (IF gla_ords \notin {{}, {sys.pg_order}}
                      THEN {PgRead(p, o.op, o.args, GlaMailed(o, mb), gla_ord) : gla_ord \in gla_ords}
                      ELSE {IF o.tag = "sys" /\ ("h" \notin DOMAIN o \/ o.h.out = <<>>)
                            THEN SysCall(p, o.op, o.args, mb, o.loc) ELSE <<>>}) :
     /\ LET sent == IF ~GlaMailTravels /\ "h" \in DOMAIN o /\ o.h.out # <<>>
                    THEN EnqSeq(mb, [i \in 1..Len(o.h.out) |-> <<o.h.out[i][1], Info(o.h.out[i][2])>>])
                    ELSE [mb |-> mb, over |-> <<>>]
        IN  IF sent.over # <<>> THEN Halt(<<"overflow", "mailbox", sent.over[1]>>, lst)
            ELSE ApplyOutcome(p, o, sent.mb, ctx, lst, gla_call)
     \* A process that dies keeps its tables until it is buried (Bury hands
     \* them to their heirs).
     /\ heap' = LET base == IF "h" \in DOMAIN o THEN Filed(p, o.h) ELSE heap
                     r    == SettledCall(p, o, mb, gla_call)
                 IN  IF o.tag = "sys" /\ halt' = <<>> /\ r.kind = "ok" /\ r.ins # <<>>
                     THEN HeapIns(base, r.ins)
                     ELSE IF GlaRegistrySource /\ FailedVia(ctx, o) THEN UnregisterVia(base, p, Elem(ctx.name, 3)) ELSE base
     /\ LET sysA0 == IF halt' = <<>> /\ FailedNamedInit(ctx, o) /\ GlobalName(ctx.name) /\ GlaNodes = {}
                  THEN [sys EXCEPT !.gn = GnWithout(@, GnSites(p), Elem(ctx.name, 2))]
                  ELSE IF halt' = <<>> /\ ~GlaRegistrySource /\ FailedVia(ctx, o)
                  THEN LET via == Elem(ctx.name, 3)
                           gla_keep(e) == ~(e.reg = Elem(via, 1) /\ e.key = Elem(via, 2) /\ e.pid = p)
                       IN [sys EXCEPT !.rg = RgPack({e \in @ : gla_keep(e)}), !.rgp = RgPack({e \in @ : gla_keep(e)})]
                  \* (a gen_statem without terminate/3 that stops with a reply
                  \* is dead now: the reply to another node goes on its way)
                  ELSE IF halt' = <<>> /\ (GlaNodes # {} \/ GlaMailTravels) /\ ~status'[p].alive /\ ctx.k \in {"statem", "sminit"}
                          /\ (o.tag = "ret" \/ (o.tag = "exit" /\ "class" \in DOMAIN o /\ o.class = TAtom("throw")))
                  THEN LET gla_v == IF o.tag = "ret" THEN o.val ELSE o.raw
                       IN  FarSent(sys, p, SmFirst(p, gla_v, ctx, SmResult(p, gla_v, ctx, mb)))
                  ELSE IF halt' # <<>> \/ ~status'[p].alive \/ frame'[p].pc \in {"gla_unname", "gla_via_unname"} THEN sys
                  \* (a call to another node: its monitor and its request)
                  ELSE IF o.tag = "call" /\ frame'[p].wait.w /\ "far" \in DOMAIN frame'[p].wait
                  THEN FarCall(p, o, mb)
                  ELSE IF GlaNoLink(p, o) THEN sys
                  \* (to another node with no link and none made: lost)
                  ELSE IF WaitMail(p, o) /\ MailNamed(p, o)
                  THEN (IF Apart(p, Elem(o.to, 2)) \/ ("noconnect" \in DOMAIN o /\
                                {NodeAt(p), Elem(o.to, 2)} \notin sys.conn \cup sys.connecting)
                        THEN sys
                        ELSE [Dial(sys, NodeAt(p), Elem(o.to, 2))
                                EXCEPT !.doomed = @ \cup {NamedSignal(sys, p, o.to, MailOf(o), "mail")}])
                  ELSE IF WaitMail(p, o) /\ Remote(p, MailDest(p, o)) /\ Apart(p, NodeAt(MailDest(p, o))) THEN sys
                  ELSE IF WaitMail(p, o) THEN [Dial(sys, NodeAt(p), IF Remote(p, MailDest(p, o)) THEN NodeAt(MailDest(p, o)) ELSE NodeAt(p))
                                                EXCEPT !.doomed = @ \cup {Signal(p, MailDest(p, o), MailOf(o), "mail")}]
                  ELSE IF o.tag \in {"send", "cast"} /\ RemoteAddress(p, o.to) /\ (o.tag = "send" \/ GlaCastDest(o.to))
                  THEN Dial(sys, NodeAt(p), AddrNode(p, o.to))
                  ELSE IF o.tag = "sys"
                  THEN (LET r == SettledCall(p, o, mb, gla_call)
                        IN  IF r.kind # "ok" THEN sys
                            \* (a registrar that is done has no list of nodes to reach)
                            ELSE IF r.born = NoProc THEN [r.sys EXCEPT !.gnReach = {x \in @ : x.by # p}]
                            ELSE WithLeader(IF GlaNodes = {} THEN r.sys
                                            ELSE [r.sys EXCEPT !.place[r.born] = NodeAt(p), !.gnReach = {x \in @ : x.by # p}],
                                            r.born, Leader(p), NodeAt(p)))
                  \* (the tag of a call is [alias | Ref], as gen:call makes it)
                  ELSE IF o.tag = "call" /\ frame'[p].wait.w /\ "ref" \in DOMAIN frame'[p].wait /\ frame'[p].wait.tmo
                  THEN [sys EXCEPT !.atag = @ \cup {<<p, refc[p]>>}, !.doomed = @ \cup GlaAsked(p, o)]
                  ELSE IF GlaMailTravels /\ o.tag = "call" /\ frame'[p].wait.w /\ "ref" \in DOMAIN frame'[p].wait
                  THEN [sys EXCEPT !.doomed = @ \cup GlaAsked(p, o)]
                  \* (a result that was thrown is a result)
                  ELSE IF ctx.k \in {"statem", "sminit"} /\ o.tag = "ret"
                  THEN SmSysFar(p, o.val, ctx, mb)
                  ELSE IF ctx.k \in {"statem", "sminit"} /\ o.tag = "exit" /\ "class" \in DOMAIN o
                          /\ o.class = TAtom("throw")
                  THEN SmSysFar(p, o.raw, ctx, mb)
                  ELSE sys
            \* a GenServer taking a message stops its idle timeout; a return
            \* with a timeout starts one
            idle == IF o.tag = "ret" THEN IdleOf(o.val, ctx)
                    ELSE IF o.tag = "exit" /\ "class" \in DOMAIN o /\ o.class = TAtom("throw")
                    THEN IdleOf(o.raw, ctx)
                    ELSE NoneT
            \* (a reply for a caller on another node goes on its way)
            sysA == IF halt' # <<>> THEN sysA0
                    ELSE IF GlaMailTravels /\ "h" \in DOMAIN o /\ o.h.out # <<>>
                    THEN GlaGave(FarReplied(p, o, ctx, sysA0), p, o.h.out)
                    ELSE FarReplied(p, o, ctx, sysA0)
            \* (... and its alias ends with that: a further reply that arrives
            \* later is dropped, one that is already in the mailbox stays)
            gla_resumed == IF lst.act = "resume" /\ (frame[p].wait.ref \in sys.atag \/ "far" \in DOMAIN frame[p].wait)
                           THEN [sysA EXCEPT !.late = @ \cup {frame[p].wait.ref}] ELSE sysA
            \* (the reply of a call to another node: demonitor(Mref, [flush]))
            gla_afterCall == IF lst.act = "resume" /\ "far" \in DOMAIN frame[p].wait
                             THEN FarUnmon(gla_resumed, frame[p].wait.ref) ELSE gla_resumed
            \* (a start that gave no process: flush_EXIT/1 unlinks it. Without
            \* async_signals the exit of the link is in the mailbox, StartDone.)
            gla_unlinked == IF GlaAsyncSignals /\ lst.act = "started" /\ halt' = <<>> /\ ~IsTagged(lst.in.val, 2, "ok")
                           THEN StartUnlinked(gla_afterCall, p, frame[p].wait.to) ELSE gla_afterCall
        IN  sys' = IF halt' # <<>> \/ ctx.k \notin ServerKinds \cup {"init"} THEN gla_unlinked
                   ELSE [gla_unlinked EXCEPT !.timers = {t \in @ : t.ref # IdleRef(p)} \cup
                                               (IF idle = NoneT \/ ~status'[p].alive THEN {}
                                                ELSE {IdleTimer(p, idle)})]

Apply(p, o0, mb, ctx0, lst0) ==
  \E gla_s \in {Settle(p, o0, StackOf(ctx0))} :
    ApplySettled(p, gla_s, mb, ctx0, lst0)

\* GlaFirst already settled the segment to decide if it goes first.
\* Keep that value only for this action. The usual guards, mailbox
\* changes, stack checks and trace are the same on both paths.
ApplyReady(p, ready, segment, mb, ctx, act, msg) ==
  IF ready = {}
  THEN \E o \in {segment} :
         Apply(p, o, mb, ctx, [act |-> act, p |-> p, in |-> msg, out |-> Brief(o), loc |-> o.loc])
  ELSE \E gla_s \in ready :
         ApplySettled(p, gla_s, mb, ctx, [act |-> act, p |-> p, in |-> msg, out |-> <<>>, loc |-> ""])

-----------------------------------------------------------------------------
(* Actions *)

GlaNoFar == [look |-> {}, bad |-> FALSE]
Init ==
  /\ TLCSet(1, FALSE) /\ TLCSet(2, FALSE) /\ TLCSet(3, FALSE)   \* "said already", per probe
  /\ TLCSet(4, FALSE) /\ TLCSet(8, FALSE)
  /\ status = [p \in Procs |-> IF p \in SpareSet \cup GlaBootSet
                                 THEN [alive |-> FALSE, reason |-> TAtom("$unborn"), lc |-> TRUE]
                                 ELSE [alive |-> TRUE]]
  /\ st     = [p \in Procs |-> NoneT]
  /\ frame  = [p \in Procs |-> IF p \in SpareSet \cup GlaBootSet THEN DeadFrame ELSE InitFrame(p)]
  /\ mbox   = GlaNoMail
  /\ result = [p \in Procs |-> NoneT]
  /\ refc   = GlaNoRefs
  /\ heap   = [p \in Procs |-> EmptyHeap]
  /\ pgNet = [q \in {} |-> [seen |-> {}, pending |-> <<>>, pg_meet |-> <<>>, pg_hollow |-> {}]]
  /\ lifecycle = <<>>
  /\ gla_turn = 0 /\ gla_doze = {} /\ gla_far = GlaNoFar
  /\ sys    = SysInit
  /\ halt   = <<>>
  /\ last   = [act |-> "init"]

\* What the VIEW has for sys. While the lockers of an exchange give their
\* locks back (phase "unlock") only this is read of its two lists of nodes:
\* which third nodes are in each (GnExLocks, and a cut takes one out,
\* GnExCut), and which nodes are in one of them (who waits for the lock).
\* Which of the two has an end of the exchange makes no difference then
\* (docs/STEP41.md, step 208). The state keeps the lists: a replay reads them.
GnExSeen(ex) == [ex EXCEPT !.ga = (@ \ ex.edge) \cup ((ex.ga \cup ex.gb) \cap ex.edge), !.gb = @ \ ex.edge]
GlaSeenOf(gla_sys) == IF gla_sys.gnEx.phase = "unlock" THEN [gla_sys EXCEPT !.gnEx = GnExSeen(@)] ELSE gla_sys
GlaSysSeen == GlaSeenOf(sys)

\* TLC fingerprints this tuple for every successor. Only an exact match
\* with the default gets a 0. No function or record can itself be 0, so
\* each slot can be decoded independently. Keep last out as before.
view == <<IF GlaStaticLocal /\ status = GlaAllUp THEN 0 ELSE status,
          IF st = NoValues THEN 0 ELSE st, frame,
          IF GlaStaticLocal /\ mbox = GlaNoMail THEN 0 ELSE mbox,
          IF result = NoValues THEN 0 ELSE result,
          IF GlaStaticLocal /\ refc = GlaNoRefs THEN 0 ELSE refc,
          IF heap = EmptyHeaps THEN 0 ELSE heap,
          IF GlaStaticLocal /\ sys = SysInit THEN 0 ELSE GlaSysSeen,
          halt, pgNet, lifecycle, gla_turn, gla_doze, gla_far>>

(* Run the next segment of a process that is neither idle nor waiting. *)
RunWith(p, ready) ==
  /\ frame[p].pc \notin {"idle", "done", "exited", "smflush", "cont", "timeout_zero", "term", "smenter"}
  /\ ~frame[p].wait.w
  \* (after a receive that timed out: its continuation, told so)
  /\ ApplyReady(p, ready,
                Via5(Step, p, frame[p].pc, frame[p].env,
                     IF "timedout" \in DOMAIN frame[p].wait THEN TAtom("$timeout") ELSE TAtom("ok"),
                     HeapOf(p)),
                mbox, frame[p].ctx, "run", <<>>)
Run(p) == RunWith(p, {})

GnRunnable(p) ==
  /\ "gn" \in DOMAIN frame[p].wait
  /\ ~GnBusy(p, frame[p].wait.gn, frame[p].wait.args)

GnResume(p) ==
  /\ GnRunnable(p)
  /\ LET f == frame[p]
         o == OSys(f.wait.gn, f.wait.args, f.pc, f.env, HeapOf(p), f.wait.loc)
     IN Apply(p, o, mbox, f.ctx, [act |-> "gn_resume", p |-> p, in |-> <<>>, out |-> <<>>, loc |-> o.loc])

(* A call written out by hand: {'$gen_call', {Pid, Ref}, Request} sent as  *)
(* a plain message (how a library avoids a second monitor). The server     *)
(* handles it as a call; the reply goes to Pid as {Ref, Reply}. Whatever   *)
(* From is, the callback gets it as it is ("oddcall": no {Pid, Tag}).      *)
AsCall(m) ==
  IF /\ m.k = "info" /\ IsTagged(m.msg, 3, "$gen_call")
     /\ IsTup(Elem(m.msg, 2), 2) /\ IsPid(Elem(Elem(m.msg, 2), 1))
  THEN [k |-> "call", from |-> PidOf(Elem(Elem(m.msg, 2), 1)),
        ref |-> TagRef(Elem(Elem(m.msg, 2), 2)), req |-> Elem(m.msg, 3)]
  ELSE IF m.k = "info" /\ IsTagged(m.msg, 3, "$gen_call")
  THEN [k |-> "oddcall", from |-> Elem(m.msg, 2), req |-> Elem(m.msg, 3)]
  ELSE IF m.k = "info" /\ IsTagged(m.msg, 2, "$gen_cast")
  THEN [k |-> "cast", req |-> Elem(m.msg, 2)]
  ELSE m

(* The exit signal of its parent ends a GenServer that traps exits: it    *)
(* is not a message for handle_info/2. terminate/2 runs with the reason.   *)
(* (The parent: who started it with start_link during the run.)            *)
FromParent(p, m) ==
  /\ p \in SpareSet /\ sys.par[p] # "noproc"
  /\ m.k = "info" /\ IsTagged(m.msg, 3, "EXIT") /\ Elem(m.msg, 2) = TPid(sys.par[p])
Behaviour(p) == \/ IsServer(p)
                \/ IsStatem(p) /\ sys.sm[p].q = <<>>
ParentExit(p) ==
  /\ frame[p].pc = "idle" /\ mbox[p] # <<>> /\ Behaviour(p)
  /\ FromParent(p, Head(mbox[p]))
  /\ LET m == Head(mbox[p])
     IN  DoStop(p, Elem(m.msg, 3), st[p], [mbox EXCEPT ![p] = Tail(@)],
                [act |-> "recv", p |-> p, in |-> m, out |-> <<"exit", Elem(m.msg, 3)>>,
                 loc |-> ""])
  /\ sys' = [sys EXCEPT !.timers = {t \in @ : t.ref # IdleRef(p)}]
  /\ UNCHANGED heap

(* GenServer.stop(server, reason): the server takes the request in its    *)
(* turn, runs terminate/2 and ends with that reason (GlaPlus.Prelude has   *)
(* the caller's side).                                                     *)
(* The request is a mailbox entry of its own kind (no message a program    *)
(* sends is taken for one); the server answers it, as sys does, before it  *)
(* ends, and the caller tells by that answer whether the server ended      *)
(* because it was asked to.                                                *)
StopReq(m) == m.k = "stop"
StopAsked(p) ==
  /\ frame[p].pc = "idle" /\ mbox[p] # <<>> /\ Behaviour(p)
  /\ StopReq(Head(mbox[p]))
  /\ LET m   == Head(mbox[p])
         ack == TTup(<<TagTerm(m.ref), TAtom("ok")>>)
         lst == [act |-> "recv", p |-> p, in |-> Info(TTup(<<TAtom("stop"), m.reason>>)),
                 out |-> <<"exit", m.reason>>, loc |-> ""]
         mb  == [mbox EXCEPT ![p] = Tail(@)]
         s   == [sys EXCEPT !.timers = {t \in @ : t.ref # IdleRef(p)}]
     IN  IF GlaLater(p, m.from)
         THEN /\ DoStop(p, m.reason, st[p], mb, lst)
              /\ sys' = IF ~Alive(m.from) \/ m.ref \in sys.late THEN s
                        ELSE [s EXCEPT !.doomed = @ \cup {Signal(p, m.from, Info(ack), "mail")}]
         ELSE IF Remote(p, m.from)
         \* The acknowledgement goes out before terminate/2. It can be
         \* lost with the link or arrive after the caller closed the alias.
         \* (It is sent whether or not the alias is still one: the server
         \* cannot know, and the send makes the link when there is none.
         \* Reap drops it at the caller's node.)
         THEN /\ DoStop(p, m.reason, st[p], mb, lst)
              /\ sys' = IF Apart(p, NodeAt(m.from)) THEN s
                        ELSE [Dial(s, NodeAt(p), NodeAt(m.from)) EXCEPT
                               !.doomed = @ \cup {Signal(p, m.from, [k |-> "info", msg |-> ack, al |-> m.ref], "mail")}]
         ELSE /\ sys' = s
              /\ IF ~Alive(m.from) \/ m.ref \in sys.late THEN DoStop(p, m.reason, st[p], mb, lst)
                 ELSE IF Len(mbox[m.from]) >= MaxMailbox
                 THEN Halt(<<"overflow", "mailbox", m.from>>, lst)
                 ELSE DoStop(p, m.reason, st[p], [mb EXCEPT ![m.from] = Append(@, Info(ack))], lst)
  /\ UNCHANGED heap

(* Any other request of sys (get_state, suspend, ...) to a GenServer or a  *)
(* gen_statem: their loops are the kernel's, which does not answer them.   *)
SysReq(m) == m.k = "info" /\ IsTagged(m.msg, 3, "system") /\ IsTup(Elem(m.msg, 2), 2)
             /\ IsPid(Elem(Elem(m.msg, 2), 1))
\* (get_state is answered: {ok, State}, to the caller or, when the tag of
\* the request is gen:call's [alias | Ref], to that alias while it is one.)
SysAsked(p) ==
  /\ frame[p].pc = "idle" /\ mbox[p] # <<>> /\ Behaviour(p)
  /\ SysReq(Head(mbox[p]))
  /\ LET m    == Head(mbox[p])
         from == Elem(m.msg, 2)
         tag  == Elem(from, 2)
         via  == IsImp(tag) /\ tag.il = <<TAtom("alias")>> /\ IsRef(tag.it)
         to   == IF via THEN AliasOf(RefOf(tag.it)) ELSE PidOf(Elem(from, 1))
         lst  == [act |-> "recv", p |-> p, in |-> m, out |-> <<"none">>, loc |-> ""]
         mb   == [mbox EXCEPT ![p] = Tail(@)]
         ans  == Info(TTup(<<tag, TTup(<<TAtom("ok"), st[p]>>)>>))
         \* (to another node the answer is a message on its way, sent
         \* whether or not the alias is still one or the caller is there: it
         \* makes the link when there is none, and Reap drops it)
         gla_owner == IF via THEN RefOf(tag.it)[1] ELSE PidOf(Elem(from, 1))
         gla_away == gla_owner \in Procs /\ GlaAway(p, gla_owner)
         gla_ans == IF via THEN [k |-> "info", msg |-> ans.msg, al |-> RefOf(tag.it)] ELSE ans
         gla_again == GlaIdleAgain(sys, p)
     IN  IF Elem(m.msg, 3) # TAtom("get_state")
         THEN Halt(<<"unsupported", "a sys request to a GenServer or a gen_statem other than get_state and terminate">>, lst)
              /\ UNCHANGED sys
         ELSE IF gla_away
         THEN /\ Local(p, mb, IdleFrame, st[p], lst)
              /\ sys' = IF Apart(p, NodeAt(gla_owner)) THEN gla_again
                        ELSE [Dial(gla_again, NodeAt(p), NodeAt(gla_owner)) EXCEPT
                                !.doomed = @ \cup {Signal(p, gla_owner, gla_ans, "mail")}]
         ELSE /\ sys' = gla_again
              /\ IF to = NoProc \/ ~Alive(to) THEN Local(p, mb, IdleFrame, st[p], lst)
                 ELSE IF Len(mbox[to]) >= MaxMailbox THEN Halt(<<"overflow", "mailbox", to>>, lst)
                 ELSE Local(p, [mb EXCEPT ![to] = Append(@, ans)], IdleFrame, st[p], lst)
  /\ UNCHANGED heap

(* GenServer loop: take the oldest message and dispatch it. *)
ReceiveWith(p, ready) ==
  /\ MailboxReady(p)
  /\ frame[p].pc = "idle" /\ mbox[p] # <<>> /\ IsServer(p)
  /\ ~FromParent(p, Head(mbox[p]))
  /\ ~StopReq(Head(mbox[p])) /\ ~SysReq(Head(mbox[p]))
  /\ LET m   == AsCall(Head(mbox[p]))
         mb  == [mbox EXCEPT ![p] = AliasSeen(Tail(@))]
         ctx == CASE m.k = "call" -> [k |-> "call", from |-> m.from, ref |-> m.ref]
                  [] m.k = "oddcall" -> [k |-> "oddcall"]
                  [] m.k = "cast" -> [k |-> "cast"]
                  [] OTHER        -> [k |-> "info"]
     IN  ApplyReady(p, ready,
             CASE m.k = "call" ->
                         Via5(HandleCall, p, m.req,
                              TTup(<<TPid(m.from), TagTerm(m.ref)>>),
                              st[p], HeapOf(p))
                    [] m.k = "oddcall" -> Via5(HandleCall, p, m.req, m.from, st[p], HeapOf(p))
                    [] m.k = "cast" -> Via4(HandleCast, p, m.req, st[p], HeapOf(p))
                    [] m.k = "info" -> Via4(HandleInfo, p, m.msg, st[p], HeapOf(p))
                    [] OTHER ->   \* a stray reply reaches handle_info as {ref, value}
                         Via4(HandleInfo, p, TTup(<<TagTerm(m.ref), m.val>>),
                              st[p], HeapOf(p)),
             mb, ctx, "recv", m)
Receive(p) == ReceiveWith(p, {})

(* A waiting caller takes its reply, leaving other messages queued. *)
Resume(p) ==
  /\ Calling(p)
  /\ MailboxReady(p)
  \* (of a call to another node: the monitor goes with the reply, and a
  \* DOWN message of it that has arrived or is on its way: FarUnmon)
  /\ LET i == ReplyIdx(p)
     IN  /\ i > 0
         /\ LET m == mbox[p][i]
                rest == IF FarWait(p) THEN SelectSeq(RemoveAt(mbox[p], i), LAMBDA x : ~IsDownFor(x, FarRef(p)))
                        ELSE RemoveAt(mbox[p], i)
            IN  \E o \in {Via5(Step, p, frame[p].pc, frame[p].env, GlaReplyVal(m), HeapOf(p))} :
                  Apply(p, o, [mbox EXCEPT ![p] = AliasSeen(rest)], frame[p].ctx,
                        [act |-> "resume", p |-> p, in |-> m, out |-> Brief(o), loc |-> o.loc])

(* The callee died before replying: the caller exits with its reason, or  *)
(* a try around the call catches that exit.                                *)
(* Of a call to another node the caller knows by the DOWN message of the   *)
(* call's monitor, which it takes when no reply is before it: the reason   *)
(* is the message's, and {nodedown, Node} for noconnection (the link went, *)
(* the node stopped, or there was no link and none was made). The server   *)
(* may have handled the request all the same.                              *)
CallerDown(p) ==
  /\ Calling(p)
  /\ CallGone(p)
  /\ ReplyIdx(p) = 0
  /\ LET far == FarWait(p)
         i   == IF far THEN FarDownIdx(p) ELSE 0
         why == IF far
                THEN (IF Elem(mbox[p][i].msg, 5) = TAtom("noconnection")
                      THEN TTup(<<TAtom("nodedown"), frame[p].wait.far>>)
                      ELSE Elem(mbox[p][i].msg, 5))
                ELSE status[frame[p].wait.to].reason
         r   == TTup(<<why, frame[p].wait.mfa>>)
         lst == [act |-> IF far THEN "fardown" ELSE "down", p |-> p, in |-> <<>>,
                 out |-> <<IF far THEN "callexit" ELSE "exit", r>>, loc |-> ""]
         o   == [k |-> frame[p].pc, env |-> frame[p].env]
     IN  Raise(p, o, TAtom("exit"), r, [mbox EXCEPT ![p] = AliasSeen(IF far THEN RemoveAt(@, i) ELSE @)], frame[p].ctx, lst)
  /\ sys' = IF frame[p].wait.tmo \/ FarWait(p) THEN [sys EXCEPT !.late = @ \cup {frame[p].wait.ref}] ELSE sys
  /\ UNCHANGED heap

(* GenServer.start / start_link returns: with what the started process    *)
(* answered when its init/1 returned ({ok, Pid}, ignore), or, when it     *)
(* died in init/1, with {error, Reason}.                                   *)
\* async_signals: :all: {ok, Pid} is a message on its way. Of a start that
\* failed the answer, or the death, is there at once: it counts when what the
\* process sent before it has arrived.
GlaStartHeard(p) ==
  GlaMailTravels =>
    \/ StartIdx(p) > 0 /\ IsTagged(mbox[p][StartIdx(p)].val, 2, "ok")
    \/ ~GlaMailBehind(frame[p].wait.to, p)
StartDone(p) ==
  /\ Starting(p) /\ GlaStartHeard(p)
  \* (the answer is a signal of the new process behind what it sent of
  \* the link in init/1: those requests have arrived)
  /\ GlaAsyncSignals => ~\E d \in Between(frame[p].wait.to, p) : d[4] \in {"linkreq", "unlinkreq"}
  /\ LET i == StartIdx(p)
         q == frame[p].wait.to
         go(val, mb) ==
           \E o \in {Via5(Step, p, frame[p].pc,
                           [x \in DOMAIN frame[p].env \cup {"gla_choice"} |->
                              IF x = "gla_choice" THEN val ELSE frame[p].env[x]],
                           TAtom("ok"), HeapOf(p))} :
             Apply(p, o, mb, frame[p].ctx,
                   [act |-> "started", p |-> p, in |-> [val |-> val], out |-> Brief(o),
                    loc |-> o.loc])
         \* a start that did not give a process takes the EXIT message of
         \* the link with it (proc_lib:start_link does, for a caller that
         \* traps exits)
         exitOf(m) == m.k = "info" /\ IsTup(m.msg, 3) /\ Elem(m.msg, 1) = TAtom("EXIT")
                      /\ Elem(m.msg, 2) = TPid(q)
         noExit(mb) == LET j == FirstMatchIdx(mb[p], exitOf)
                       IN  IF j = 0 THEN mb ELSE [mb EXCEPT ![p] = RemoveAt(@, j)]
     IN  IF i > 0
         THEN LET mb == [mbox EXCEPT ![p] = AliasSeen(RemoveAt(@, i))]
              IN  go(mbox[p][i].val, IF IsTagged(mbox[p][i].val, 2, "ok") THEN mb ELSE noExit(mb))
         ELSE /\ ~Alive(q)
              /\ go(TTup(<<TAtom("error"), status[q].reason>>),
                    noExit([mbox EXCEPT ![p] = AliasSeen(@)]))

(* A start with a finite timeout gives up while init/1 has not returned:   *)
(* proc_lib unlinks the process, kills it, and the start returns           *)
(* {error, timeout}. An answer the process may still send is dropped.      *)
(* Like a call's timeout this may happen at any moment while the start     *)
(* waits (with the clock: when the time has come), within the budget       *)
(* MaxCallTimeouts.                                                        *)
StartTimeout(p) ==
  /\ Starting(p) /\ frame[p].wait.stmo /\ StartIdx(p) = 0
  /\ Alive(frame[p].wait.to)
  /\ sys.ctmo < MaxCallTimeouts
  /\ GlaClock => frame[p].wait.at <= sys.now
  /\ LET q   == frame[p].wait.to
         val == TTup(<<TAtom("error"), TAtom("timeout")>>)
     IN  /\ frame' = [frame EXCEPT ![p] =
                        [@ EXCEPT !.wait = NoWait,
                                  !.env = [x \in DOMAIN frame[p].env \cup {"gla_choice"} |->
                                             IF x = "gla_choice" THEN val ELSE frame[p].env[x]]]]
         \* (unlink(Pid), then exit(Pid, kill): the two are signals of p to q
         \* in that order, so q's half is gone when it is killed)
         /\ sys' = LET gla_s == StartUnlinked([sys EXCEPT !.ctmo = @ + 1,
                                                          !.late = @ \cup {frame[p].wait.start}], p, q)
                    IN [gla_s EXCEPT !.doomed = @ \cup {<<q, TAtom("kill"), p, "exit", PosIn(gla_s, p, q)>>}]
         /\ last' = [act |-> "down", p |-> p, in |-> <<>>,
                     out |-> <<"start_timeout", q>>, loc |-> ""]
  /\ UNCHANGED <<status, st, mbox, result, refc, heap, halt>>

(* A call with a finite timeout gives up: the caller exits with            *)
(* {timeout, {Module, call, Args}} or a try around the call catches that.  *)
(* The request stays where it is (queued, or being handled), and its       *)
(* answer will be dropped. Time is not modelled: this may happen at any    *)
(* moment while the call waits, MaxCallTimeouts times in a behaviour.      *)
CallTimeout(p) ==
  /\ Calling(p) /\ frame[p].wait.tmo /\ ReplyIdx(p) = 0
  /\ sys.ctmo < MaxCallTimeouts
  /\ GlaClock => frame[p].wait.at <= sys.now
  \* (of a call to another node: demonitor(Mref, [flush]) takes the monitor
  \* and its alias away, and a DOWN message that has arrived or is on its
  \* way: FarUnmon)
  /\ LET r   == TTup(<<TAtom("timeout"), frame[p].wait.mfa>>)
         lst == [act |-> IF FarWait(p) THEN "fartimeout" ELSE "down", p |-> p, in |-> <<>>,
                 out |-> <<IF FarWait(p) THEN "callexit" ELSE "exit", r>>, loc |-> ""]
         o   == [k |-> frame[p].pc, env |-> frame[p].env]
         rest == IF FarWait(p) THEN SelectSeq(mbox[p], LAMBDA x : ~IsDownFor(x, FarRef(p))) ELSE mbox[p]
     IN  Raise(p, o, TAtom("exit"), r, [mbox EXCEPT ![p] = AliasSeen(rest)], frame[p].ctx, lst)
  /\ sys' = LET s == [sys EXCEPT !.ctmo = @ + 1, !.late = @ \cup {frame[p].wait.ref}]
            IN  IF FarWait(p) THEN FarUnmon(s, frame[p].wait.ref) ELSE s
  /\ UNCHANGED heap

(* handle_continue: the next thing the server does, before its mailbox. *)
Cont(p) ==
  /\ frame[p].pc \in {"cont", "timeout_zero"}
  /\ LET cont == frame[p].pc = "cont"
     IN \E o \in {IF cont THEN Via4(HandleContinue, p, frame[p].env.arg, st[p], HeapOf(p))
                    ELSE Via4(HandleInfo, p, frame[p].env.arg, st[p], HeapOf(p))} :
       Apply(p, o, mbox, [k |-> IF cont THEN "cont" ELSE "info"],
             [act |-> "run", p |-> p, in |-> <<>>, out |-> Brief(o), loc |-> o.loc])

(* terminate/2, with the reason the server is stopping for. *)
Terminate(p) ==
  /\ frame[p].pc = "term"
  /\ \E o \in {Via4(HandleTerminate, p,
                     IF "arg" \in DOMAIN frame[p].env THEN frame[p].env.arg ELSE frame[p].env.reason,
                     st[p], HeapOf(p))} :
       Apply(p, o, mbox,
             IF "rep" \in DOMAIN frame[p].env
             THEN [k |-> "term", reason |-> frame[p].env.reason, rep |-> frame[p].env.rep]
             ELSE [k |-> "term", reason |-> frame[p].env.reason],
             [act |-> "run", p |-> p, in |-> <<>>, out |-> Brief(o), loc |-> o.loc])

(* A message as the term a receive sees. *)
AsTerm(m) ==
  CASE m.k = "info" -> m.msg
    [] m.k = "call" -> TTup(<<TAtom("$gen_call"),
                              TTup(<<TPid(m.from), TagTerm(m.ref)>>), m.req>>)
    [] m.k = "cast" -> TTup(<<TAtom("$gen_cast"), m.req>>)
    [] m.k = "event" -> TTup(<<TAtom("$gen_event"), m.type, m.content>>)
    [] m.k = "stop" -> TTup(<<TAtom("system"),
                              TTup(<<TPid(m.from), TagTerm(m.ref)>>),
                              TTup(<<TAtom("terminate"), m.reason>>)>>)
    [] OTHER        -> TTup(<<TagTerm(m.ref), m.val>>)

RecvIdx(p) ==
  FirstMatchIdx(mbox[p], LAMBDA m : Via5(RecvMatch, p, frame[p].pc, frame[p].env,
                                         AsTerm(m), HeapOf(p)))

(* receive: the oldest message that some clause accepts is taken and the   *)
(* others stay queued. With an `after` clause, the timeout may happen      *)
(* whenever no queued message is accepted (time is not modelled).          *)
RecvWith(p, ready) ==
  /\ Receiving(p) /\ MailboxReady(p)
  \* The guard, the selected message and its removal use the same match.
  \* A LET here can scan the mailbox again at every use of i.
  /\ \E i \in {RecvIdx(p)} :
         \/ /\ i > 0
            /\ LET m == mbox[p][i]
               IN  ApplyReady(p, ready,
                       Via5(Step, p, frame[p].pc, frame[p].env,
                                  TTup(<<TAtom("$msg"), AsTerm(m)>>), HeapOf(p)),
                       [mbox EXCEPT ![p] = AliasSeen(RemoveAt(@, i))], frame[p].ctx,
                       "receive", m)
         \/ /\ i = 0
            /\ frame[p].wait.after # TAtom("infinity")
            /\ GlaClock => frame[p].wait.at <= sys.now
            \* The timeout is a step of its own: the code after it runs in
            \* the next one. Taken together with that code's first effect, a
            \* message that arrives after the receive has given up and before
            \* (say) the demonitor that follows had no state to arrive in:
            \* it could only come earlier, where the receive takes it. That
            \* window is where Task.await/2 left its reply (Elixir #16114).
            /\ Local(p, [mbox EXCEPT ![p] = AliasSeen(@)],
                     [frame[p] EXCEPT !.wait = [w |-> FALSE, timedout |-> TRUE]], st[p],
                     [act |-> "timeout", p |-> p, in |-> <<>>, out |-> <<"timed_out">>, loc |-> ""])
            /\ UNCHANGED <<heap, sys>>
Recv(p) == RecvWith(p, {})

(* gen_statem loop: the next event is the head of the process's own queue *)
(* if there is one, else the oldest message.                               *)
SmStep(p) ==
  /\ MailboxReady(p)
  /\ frame[p].pc = "idle" /\ IsStatem(p)
  /\ sys.sm[p].q # <<>> \/ mbox[p] # <<>>
  /\ sys.sm[p].q = <<>> => /\ ~StopReq(Head(mbox[p])) /\ ~SysReq(Head(mbox[p]))
                           /\ ~FromParent(p, Head(mbox[p]))
  /\ LET internal == sys.sm[p].q # <<>>
         ev  == IF internal THEN Head(sys.sm[p].q) ELSE SmEvent(AsCall(Head(mbox[p])))
         mb  == [mbox EXCEPT ![p] = AliasSeen(IF internal THEN @ ELSE Tail(@))]
         ctx == [k |-> "statem", ev |-> ev, internal |-> internal]
     IN  \E o \in {Via6(HandleEvent, p, ev.type, ev.content,
                         Elem(st[p], 1), Elem(st[p], 2), HeapOf(p))} :
           Apply(p, o, mb, ctx,
                 [act |-> "event", p |-> p, in |-> ev, out |-> Brief(o), loc |-> o.loc])

(* The remaining replies of a gen_statem callback, one per step. *)
SmFlush(p) ==
  /\ frame[p].pc = "smflush"
  /\ LET e    == frame[p].env
         e1   == EnqSeq(mbox, Near(p, <<Head(e.rest)>>))
         far  == FarSent(sys, p, <<Head(e.rest)>>)
         more == Tail(e.rest)
         lst  == [act |-> "reply", p |-> p, in |-> <<>>,
                  out |-> <<"reply", Head(e.rest)[1], Head(e.rest)[2].val>>, loc |-> ""]
     IN  IF e1.over # <<>> THEN Halt(<<"overflow", "mailbox", e1.over[1]>>, lst) /\ UNCHANGED <<heap, sys>>
         ELSE IF more # <<>>
         THEN Local(p, e1.mb, [frame[p] EXCEPT !.env.rest = more], st[p], lst) /\ sys' = far /\ UNCHANGED heap
         ELSE IF e.stop
         THEN DoStop(p, e.reason, st[p], e1.mb, lst) /\ sys' = far /\ UNCHANGED heap
         ELSE Local(p, e1.mb, e.next, st[p], lst) /\ sys' = far /\ UNCHANGED heap

(* A state enter call: the callback with enter and the state it comes from. *)
SmEnter(p) ==
  /\ frame[p].pc = "smenter"
  /\ LET ev  == [type |-> TAtom("enter"), content |-> frame[p].env.old]
         ctx == GlaEnterCtx(ev, frame[p].env)
     IN  \E o \in {Via6(HandleEvent, p, ev.type, ev.content,
                         Elem(st[p], 1), Elem(st[p], 2), HeapOf(p))} :
           Apply(p, o, mbox, ctx,
                 [act |-> "event", p |-> p, in |-> ev, out |-> Brief(o), loc |-> o.loc])

(* A signal to a name of another node arrives (step 119): that node looks  *)
(* the name up now. A message goes to the process that has the name, or is *)
(* dropped. A monitor is one of that process from now on (sys.mons, as a   *)
(* monitor of a pid is), or noproc goes on its way back, in line with what *)
(* the carrier sent to the caller (an entry of six elements, a DOWN that   *)
(* is told from the others by its length: the link that goes turns it into *)
(* noconnection).                                                          *)
ReapNamed(d) ==
  /\ Len(d) = 7 /\ d[4] # "erpc"
  /\ halt = <<>> /\ GlaAfterUp(d)
  /\ {NodeAt(d[3]), NodeAt(d[1])} \notin sys.connecting
  /\ \A e \in Between(d[3], d[1]) : e[5] >= d[5]
  \* (what its sender sent to the node before it has arrived, and no
  \* earlier signal to a name is still on its way)
  /\ d[7] = {} /\ NotBefore(d)
  /\ LET h    == ResAt(d[3], d[6])
         q    == IF h # NoProc /\ Alive(h) THEN h ELSE NoProc
         rest == Passed(sys.doomed, d)
         mon  == d[4] = "monitor" /\ Alive(d[3])
         \* (the trace says it of the receiver, or of the sender when
         \* there is none)
         lst  == [act |-> "signal", p |-> IF q = NoProc THEN d[3] ELSE q, in |-> <<>>,
                  out |-> <<IF q # NoProc THEN "named" ELSE IF IsPid(d[6]) THEN "named_gone" ELSE "named_nobody", d[4], d[6]>>, loc |-> ""]
     IN IF d[4] = "mail" /\ q # NoProc /\ Len(mbox[q]) >= MaxMailbox
        THEN Halt(<<"overflow", "mailbox", q>>, lst) /\ UNCHANGED <<heap, sys>>
        ELSE /\ mbox' = IF d[4] = "mail" /\ q # NoProc THEN [mbox EXCEPT ![q] = Append(@, d[2])] ELSE mbox
             /\ sys' = [sys EXCEPT
                          !.mons = IF mon /\ q # NoProc
                                   THEN @ \cup {[ref |-> RefOf(d[2]), by |-> d[3], of |-> q, obj |-> d[6]]} ELSE @,
                          !.doomed = IF mon /\ q = NoProc
                                     THEN rest \cup {<<d[3], DownMsg(RefOf(d[2]), d[6], TAtom("noproc")), d[1], "down",
                                                       PosIn([sys EXCEPT !.doomed = rest], d[1], d[3]), d[6]>>}
                                     ELSE rest]
             /\ last' = lst
             /\ UNCHANGED <<status, frame, st, result, refc, halt, heap>>

ReapRpc(d) ==
  /\ d[4] = "erpc" /\ halt = <<>> /\ GlaAfterUp(d)
  /\ {NodeAt(d[3]), NodeAt(d[1])} \notin sys.connecting
  /\ \A e \in Between(d[3], d[1]) : e[5] >= d[5]
  /\ d[7] = {} /\ NotBefore(d)
  /\ LET p == d[3]
         req == d[2]
         lst == [act |-> "erpc", p |-> p, in |-> NodeAt(d[1]), out |-> <<>>, loc |-> ""]
     IN IF FreeSpares = {} THEN Halt(<<"overflow", "spawn", p>>, lst) /\ UNCHANGED <<sys, heap>>
        ELSE LET q == FirstSpare
             IN /\ sys' = [WithLeader(sys, q, req.leader, NodeAt(d[1])) EXCEPT
                             !.place[q] = NodeAt(d[1]), !.doomed = Passed(@, d),
                             !.rpcw = IF req.call THEN @ \cup {q} ELSE @,
                             !.mons = IF req.watch /\ Alive(p) THEN @ \cup {RpcMon(p, q, req.r)} ELSE @]
                /\ status' = [status EXCEPT ![q] = [alive |-> TRUE]]
                /\ frame' = [frame EXCEPT ![q] = SpawnFrame(req.job)]
                /\ last' = [lst EXCEPT !.out = <<"spawn", q, IF req.watch THEN TAtom("monitor") ELSE TAtom("none")>>]
                /\ UNCHANGED <<st, mbox, result, refc, halt, heap>>

(* A link or unlink request arrives at its peer (steps 128 and 148).       *)
ReapLink(d) ==
  /\ d[4] \in {"linkreq", "unlinkreq"}
  /\ halt = <<>> /\ GlaAfterUp(d)
  /\ {NodeAt(d[3]), NodeAt(d[1])} \notin sys.connecting
  /\ \A e \in Between(d[3], d[1]) : e[5] >= d[5]
  /\ NotBefore(d)
  /\ LET q    == d[1]
         p    == d[3]
         rest == Passed(sys.doomed, d)
         gla_new == d[4] = "linkreq" /\ Alive(q) /\ d[2] # LinkVoid /\ ~Unlinking(q, p)
     IN  /\ sys' = [sys EXCEPT
                      !.flk = IF gla_new THEN @ \cup {<<q, p>>}
                              ELSE IF d[4] = "unlinkreq" THEN @ \ {<<q, p>>} ELSE @,
                      !.doomed = IF d[4] = "linkreq" /\ ~Alive(q) /\ Alive(p) /\ d[2] # LinkCut
                                 THEN rest \cup {<<p, TAtom("noproc"), q, "farexit", PosIn([sys EXCEPT !.doomed = rest], q, p)>>}
                                 ELSE IF d[4] = "unlinkreq"
                                 THEN {IF x[1] = p /\ x[3] = q /\ x[4] = "linkreq" THEN [x EXCEPT ![2] = LinkVoid] ELSE x : x \in rest}
                                 ELSE rest]
         /\ last' = [act |-> "signal", p |-> IF Alive(q) THEN q ELSE p, in |-> <<>>,
                     out |-> <<"signal", IF d[4] = "linkreq" /\ ~Alive(q) THEN "linkreq_gone" ELSE d[4]>>, loc |-> ""]
         /\ UNCHANGED <<status, frame, mbox, st, result, refc, halt, heap>>

(* An exit signal kills a process that does not trap exits. *)
Reap(d) ==
  \* (not a signal to a name, which ReapNamed takes, or ReapLink's)
  /\ Len(d) # 7 /\ d[4] \notin {"linkreq", "unlinkreq"}
  /\ halt = <<>> /\ GlaAfterUp(d)
  /\ (~Remote(d[3], d[1]) \/ {NodeAt(d[3]), NodeAt(d[1])} \notin sys.connecting)
  /\ (d[4] # "monitor" \/ Alive(d[1]) \/ ~Unburied(d[1]))
  /\ \A e \in Between(d[3], d[1]) : e[5] >= d[5]
  \* (a signal to a name that the sender sent to the node earlier is first)
  \* (and so is one that a process sent before it ended, whose news d is)
  \* (... or the noproc for a monitor of its pid)
  /\ (Sent(d) \/ LastNews(d) \/ (Len(d) = 6 /\ IsPid(d[6]))) => NotBefore(d)
  \* A LET is expanded at each use. Evaluate the signal kind once for
  \* the mailbox, process state and trace.
  /\ \E gla_kind \in {SignalKind(d)} :
     LET q == d[1]
         \* (the untrappable one; the reason kill of a link is another thing)
         gla_killed == gla_kind \in {"exit", "gnexit"} /\ d[2] = TAtom("kill")
         reason == IF gla_killed THEN TAtom("killed") ELSE d[2]
         msg == IF gla_kind \in {"mail", "down"} THEN d[2] ELSE ExitMsg(d[3], reason)
         \* A monitor alias stays active until its DOWN arrives. Messages
         \* already accepted through the alias belong to the receiver.
         closed == {a.ref : a \in {a \in sys.als : gla_kind = "down" /\ a.mode = "demonitor"
                               /\ IsDownFor(d[2], TRef(a.ref[1], a.ref[2]))}}
         seen(m) == IF "al" \in DOMAIN m /\ m.al \in closed THEN Info(m.msg) ELSE m
         \* (a reply from another node whose alias has ended is dropped)
         \* (and so is a message sent through an alias that has ended)
         gla_stale == gla_kind = "mail" /\ ((d[2].k = "reply" /\ ~FarReplyLands(q, d[2].ref))
                                        \/ ("al" \in DOMAIN d[2] /\ AliasOf(d[2].al) = NoProc))
         \* (the exit signal of a link that q has no half of any more)
         gla_void == gla_kind = "farexit" /\ <<q, d[3]>> \notin sys.flk
         gla_mail == (gla_kind \in {"mail", "down"} /\ ~gla_stale) \/ (~gla_void /\ gla_kind # "monitor" /\ gla_kind \notin {"mail", "down"} /\ q \in sys.trap /\ ~gla_killed)
         gla_deadly == ~gla_void /\ gla_kind \notin {"monitor", "mail", "down"} /\ Alive(q) /\ ~gla_mail /\ reason # TAtom("normal")
     IN  \E gla_kill \in {gla_deadly} :
     LET lst == [act |-> IF gla_kill THEN "killed" ELSE "signal", p |-> q, in |-> <<>>,
                 out |-> IF gla_kill THEN <<"exit", reason>>
                         ELSE IF d[4] = "mail" /\ GlaLater(d[3], q)
                         THEN <<IF Alive(q) /\ gla_mail THEN "gla_arrives" ELSE "gla_dropped", d[3], AsTerm(d[2])>>
                         ELSE <<"signal", IF gla_kind = "gnexit" THEN "exit" ELSE gla_kind>>, loc |-> ""]
     IN IF Alive(q) /\ gla_mail /\ Len(mbox[q]) >= MaxMailbox
        THEN Halt(<<"overflow", "mailbox", q>>, lst) /\ UNCHANGED <<heap, sys>>
        ELSE /\ status' = IF gla_kill THEN [status EXCEPT ![q] = [alive |-> FALSE, reason |-> reason]] ELSE status
             /\ frame' = IF gla_kill THEN [frame EXCEPT ![q] = DeadFrame] ELSE frame
             /\ mbox' = IF gla_kill THEN [mbox EXCEPT ![q] = <<>>]
                        ELSE IF Alive(q) /\ gla_mail THEN [mbox EXCEPT ![q] = Append(IF closed = {} THEN @ ELSE [i \in DOMAIN @ |-> seen(@[i])], msg)] ELSE mbox
             /\ sys' = [sys EXCEPT !.als = {a \in @ : a.ref \notin closed}, !.doomed = Passed(@, d),
                                   !.flk = IF gla_kind = "farexit" THEN @ \ {<<q, d[3]>>} ELSE @]
             /\ last' = lst
             /\ UNCHANGED <<st, result, refc, halt, heap>>

\* some tables of a process, in the order in which it got them
RECURSIVE GlaTabSeq(_, _)
GlaTabSeq(tabs, S) ==
  IF S = {} THEN <<>>
  ELSE LET t == CHOOSE t \in S : \A u \in S \ {t} : GlaKeyLess(GlaTabKey(tabs[t]), GlaTabKey(tabs[u]))
       IN  <<t>> \o GlaTabSeq(tabs, S \ {t})
\* monitors in the order in which each process asked for its own
RECURSIVE GlaMonSeq(_)
GlaMonSeq(S) ==
  IF S = {} THEN <<>>
  ELSE LET m == CHOOSE m \in S : \A n \in S : m.ref[2] <= n.ref[2]
       IN  <<m>> \o GlaMonSeq(S \ {m})
\* the tables of p that go to a living heir when p ends, and the heaps then
GlaInherit(p) ==
  LET tabs == heap[p].tabs
  IN  GlaTabSeq(tabs, {t \in DOMAIN tabs : tabs[t].heir # <<>> /\ tabs[t].heir[1] # p /\ Alive(tabs[t].heir[1])})
\* Only a transfer with gift data sends a message.
GlaGifts(p, tabs) == SelectSeq(tabs, LAMBDA t : Len(heap[p].tabs[t].heir) = 2)
GlaInheritMsg(p, t) ==
  Info(TTup(<<TAtom("ETS-TRANSFER"), t, TPid(p), heap[p].tabs[t].heir[2]>>))
GlaInherited(p, gla_seq, gla_own) ==
  LET tabs  == heap[p].tabs
      gla_at(t) == CHOOSE i \in 1..Len(gla_seq) : gla_seq[i] = t
  IN  [q \in Procs |->
         IF q = p THEN gla_own
         ELSE [heap[q] EXCEPT !.tabs =
                 [t \in DOMAIN @ \cup {t \in {gla_seq[i] : i \in 1..Len(gla_seq)} : tabs[t].heir[1] = q} |->
                    IF t \in DOMAIN @ THEN @[t]
                    ELSE GlaGotTab(q, [tabs[t] EXCEPT !.owner = q], gla_at(t))]]]
(* With async_signals a dead process is buried later, and others run        *)
(* before. They can know that it is dead (Process.alive?/1, whereis, a     *)
(* call), and ERTS has deleted or handed over its tables before anybody    *)
(* can: the tables go first (erts_continue_exit_process). So where others  *)
(* can tell, a process that ends with tables gives them up before any      *)
(* process takes a step (CalmWith). The message to an heir is a signal     *)
(* behind what the dead process has sent it.                               *)
GlaTabsGo(p) ==
  /\ halt = <<>> /\ GlaTabsFirst(p)
  /\ LET inherit == GlaInherit(p)
         gla_seq == GlaGifts(p, inherit)
         mine(i) == {j \in 1..(i - 1) : heap[p].tabs[gla_seq[j]].heir[1] = heap[p].tabs[gla_seq[i]].heir[1]}
         to(i)   == heap[p].tabs[gla_seq[i]].heir[1]
     IN  /\ sys' = [sys EXCEPT !.doomed = @ \cup
                      {<<to(i), GlaInheritMsg(p, gla_seq[i]), p, "mail", SignalPos(p, to(i)) + Cardinality(mine(i))>> :
                         i \in 1..Len(gla_seq)}]
         /\ heap' = GlaInherited(p, inherit, [heap[p] EXCEPT !.tabs = EmptyHeap.tabs])
         /\ last' = [act |-> "bury", p |-> p, in |-> <<>>, out |-> <<"gla_tables", Cardinality(DOMAIN heap[p].tabs)>>, loc |-> ""]
         /\ UNCHANGED <<status, st, frame, mbox, result, refc, halt>>

(* What a death causes: EXIT messages to linked processes that trap exits, *)
(* exit signals to those that do not (unless the reason is normal), DOWN   *)
(* messages to monitoring processes. Those for a process of another node   *)
(* are signals on their way (FarNews); an exit signal is one whatever the  *)
(* reason is, and whether that process traps exits is asked when it        *)
(* arrives (Reap): the link that goes can make it noconnection.            *)
GlaBuried(p) ==
  \* (what is on its way inside a node arrives first, but not what is on
  \* its way between two nodes: OnWire. What p itself has on its way there
  \* stays ahead of its news: SignalPos, LastNews.)
  /\ halt = <<>> /\ Unburied(p) /\ (GlaAsyncSignals \/ \A d \in HardDoom : OnWire(d))
  /\ ~GlaTabsFirst(p)
  /\ LET reason   == status[p].reason
         peers    == {q \in Procs \ {p} : {p, q} \in sys.links /\ Alive(q)}
         \* (the other ends of p's halves, where the connection of the link
         \* is still there)
         halves   == {q \in Procs : <<p, q>> \in sys.flk /\ Alive(q) /\ ~IsCut(p, q)}
         trapping == {q \in peers : q \in sys.trap}
         exits    == {<<q, ExitMsg(p, reason)>> : q \in trapping}
         \* The target can exit before a requested monitor reaches it.
         \* spawn_monitor installs the monitor atomically and has no marker.
         pending  == {RefOf(d[2]) : d \in {d \in sys.doomed : d[4] = "monitor" /\ d[1] = p /\ Len(d) = 5}}
         \* (an erpc worker ends with exit({Ref, return, Value}), as
         \* erpc:execute_call/4 does: its reason is the result, for the
         \* request's monitor and for everybody else)
         news(m) == IF m.ref \in pending THEN TAtom("noproc") ELSE reason
         downs    == {m \in sys.mons : m.of = p /\ Alive(m.by)}
         down(m)  == <<m.by, DownMsg(m.ref, m.obj, news(m))>>
         \* (those that are signals on their way: to another node, and with
         \* async_signals all)
         ondown   == {m \in downs : GlaAsyncSignals \/ Remote(p, m.by)}
         \* (the monitors one process has of p: in the order in which it
         \* asked for them. Real nodes have no such order between nodes: a
         \* third monitor's message came before the second's.)
         before(m) == IF Remote(p, m.by) THEN 0
                      ELSE Cardinality({n \in ondown : n.by = m.by /\ n.ref[2] < m.ref[2]})
         \* a table with a living heir goes to it; the
         \* others are deleted. In the order in which p got them.
         inherit  == GlaInherit(p)
         gla_gifts == GlaGifts(p, inherit)
         moves    == [i \in 1..Len(gla_gifts) |-> <<heap[p].tabs[gla_gifts[i]].heir[1], GlaInheritMsg(p, gla_gifts[i])>>]
         \* (ERTS: the tables first, then the links, then the monitors)
         ended    == {m.ref : m \in {m \in sys.mons : m.of = p /\ (GlaAsyncSignals \/ ~Remote(p, m.by))}}
         \* (async_signals: :all: the alias ends when the DOWN message arrives, behind those, Reap)
         strip(m) == IF ~GlaMailTravels /\ "al" \in DOMAIN m /\ m.al \in ended THEN Info(m.msg) ELSE m
         gla_first == EnqSeq(mbox, moves)
         second   == IF gla_first.over # <<>> THEN gla_first ELSE EnqSet(gla_first.mb, exits)
         gla_delivery == IF GlaAsyncSignals THEN gla_first ELSE IF second.over # <<>> THEN second
                         ELSE LET gla_seq == GlaMonSeq(downs \ ondown)
                              IN  EnqSeq(second.mb, [i \in 1..Len(gla_seq) |-> down(gla_seq[i])])
         lst      == [act |-> "bury", p |-> p, in |-> <<>>,
                      out |-> <<"signals", Cardinality(exits) + Cardinality(halves) + Cardinality(downs)>>, loc |-> ""]
     IN  /\ (\A i \in 1..Len(moves) : Between(p, moves[i][1]) = {})
         \* Bind the result after the ordering check. Otherwise TLC repeats
         \* the whole delivery for each mailbox and each message in it.
         /\ \E res \in {gla_delivery} :
            IF res.over # <<>>
            THEN Halt(<<"overflow", "mailbox", res.over[1]>>, lst) /\ UNCHANGED <<heap, sys>>
            \* (What p sent through an alias that its DOWN message ends was
            \* sent before it died, and signals of one process arrive in
            \* order: those messages have arrived, they are not taken back.)
            ELSE /\ mbox' = [q \in Procs |-> [i \in DOMAIN res.mb[q] |-> strip(res.mb[q][i])]]
                 /\ sys'  = [sys EXCEPT
                               !.links  = {l \in @ : p \notin l},
                               !.flk    = {h \in @ : h[1] # p},
                               !.mons   = {m \in @ : m.of # p /\ m.by # p},
                               \* (the DOWN message ends an [alias: :demonitor]: here, or
                               \* in Reap when it is on its way)
                               !.als    = {a \in @ : a.ref[1] # p /\
                                             ~(~GlaAsyncSignals /\ a.mode = "demonitor" /\
                                               \E m \in sys.mons : m.of = p /\ m.ref = a.ref /\ ~Remote(p, m.by))},
                               !.trap   = @ \ {p},
                               !.reg    = {e \in @ : e[2] # p},
                               \* (a registry or a pg scope that ends takes its entries along)
                               \* (its own entries stay until RgForget)
                               !.rg     = {e \in @ : e.owner # p},
                               !.rgp    = {e \in @ : e.owner # p},
                               !.rgk    = {e \in @ : e.owner # p},
                               !.rgm    = {e \in @ : e.owner # p},
                               \* (a member that ends stays listed until PgForget)
                               !.pg     = {e \in @ : e[1] # p},
                               !.pgWatch = {w \in @ : w.by # p /\ w.scope # p},
                               !.pgs    = {e \in @ : e[2] # p},
                               !.glCalls = {x \in @ : x.by # p},
                               !.gl     = {e \in @ : e.pid # p},
                               !.ldr    = {e \in @ : e[1] # p},
                               !.atag   = {r \in @ : r[1] # p},
                               !.mtag   = {e \in @ : e[1][1] # p},
                               !.sm[p]  = [q |-> <<>>, post |-> <<>>],
                               !.doomed = {IF d[4] = "mail" /\ d[3] = p THEN [d EXCEPT ![2] = strip(@)] ELSE d :
                                             \* (what is on its way to p, nobody hears)
                                             d \in (IF GlaAsyncSignals THEN {d \in @ : ~(d[1] = p /\ (FarNews(d) \/ (d[4] = "mail" /\ GlaLater(d[3], p))))}
                                                   ELSE WithoutFor(@, p))} \cup
                                 (IF GlaAsyncSignals THEN {Signal(p, q, reason, "link") : q \in peers}
                                  ELSE IF reason = TAtom("normal") THEN {}
                                  ELSE {<<q, reason, p, "link", 0>> : q \in peers \ trapping})
                                 \cup {Signal(p, q, reason, "farexit") : q \in halves}
                                 \cup {<<m.by, down(m)[2], p, "down", SignalPos(p, m.by) + 1 + before(m)>> : m \in ondown}]
                 /\ heap' = GlaInherited(p, inherit, EmptyHeap)
                 /\ last' = lst
                 /\ UNCHANGED <<status, st, frame, result, refc, halt>>
\* (with async_signals the tables go in a step of their own)
Bury(p) == GlaTabsGo(p) \/ GlaBuried(p)

(* A pending timer fires. Time is not modelled: any pending timer may fire *)
(* at any moment at which a process could take a step (Calm), whatever is  *)
(* on its way, at most MaxTimerFires times in a behaviour. A timer for  *)
(* a process that is gone is dropped.                                      *)
TimerAck(mb, t, res) ==     \* the answer to cancel_timer(Ref, async: true)
  IF t.ack # NoProc /\ Alive(t.ack)
  THEN [mb EXCEPT ![t.ack] = Append(@, Info(TTup(<<TAtom("cancel_timer"),
                                                   TRef(t.ref[1], t.ref[2]), res>>)))]
  ELSE mb
AckFull(t) == t.ack # NoProc /\ Alive(t.ack) /\ Len(mbox[t.ack]) >= MaxMailbox
\* A timer for a name that nobody has now: with the clock it waits for
\* its time, at which the name may have a process.
NamedWait(t) == GlaClock /\ IsAtom(t.to) /\ ~t.gone /\ t.at > sys.now
Fire(t) ==
  /\ halt = <<>> /\ Calm /\ ~t.done /\ ~t.fly
  /\ LET q == ResAt(t.ref[1], t.to)
     IN  IF q = NoProc \/ ~Alive(q)
         THEN /\ ~NamedWait(t)
              /\ LET lst == [act |-> "fire", p |-> t.ref[1], in |-> <<>>,
                             out |-> <<"timer_dropped", t.msg>>, loc |-> ""]
                 IN  IF AckFull(t) THEN Halt(<<"overflow", "mailbox", t.ack>>, lst)
                                        /\ UNCHANGED <<heap, sys>>
                     ELSE /\ sys'  = [sys EXCEPT !.timers = @ \ {t}]
                          /\ last' = lst
                          /\ mbox' = TimerAck(mbox, t, TimeLeft(t))
                          /\ UNCHANGED <<status, st, frame, result, refc, heap, halt>>
         ELSE /\ ~Spent(t)
              \* an idle timeout: only while nothing has arrived
              /\ t.ref = IdleRef(q) => mbox[q] = <<>>
              \* with the clock: when its time has come, and after the
              \* earlier timers for the same process (an idle timeout that
              \* a message has overtaken does not count)
              /\ GlaClock => /\ t.at <= sys.now
                              /\ \A u \in sys.timers :
                                    (ResAt(u.ref[1], u.to) = q /\ ~u.gone /\ ~Spent(u)
                                     /\ ~(u.ref = IdleRef(q) /\ mbox[q] # <<>>)) => u.at >= t.at
              \* With async_signals a timer of the program's own (send_after,
              \* start_timer) has fired before its message is there: until
              \* Land, cancel_timer says false and the mailbox does not have
              \* it. (Elixir #16020: Task.await_many/2 left that message.)
              /\ IF GlaAsyncSignals /\ t.kind \notin {"sm", "idle"} /\ t.ack = NoProc
                 THEN /\ sys' = [sys EXCEPT !.timers = (@ \ {t}) \cup {[t EXCEPT !.fly = TRUE]},
                                            !.fired[Counter(t)] = @ + 1]
                      /\ last' = [act |-> "fire", p |-> q, in |-> <<>>,
                                  out |-> <<"timer_sent", t.msg>>, loc |-> ""]
                      /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>
                 ELSE IF Len(mbox[q]) >= MaxMailbox
                 THEN Halt(<<"overflow", "mailbox", q>>,
                           [act |-> "fire", p |-> q, in |-> <<>>,
                            out |-> <<"timer", t.msg>>, loc |-> ""])
                      /\ UNCHANGED <<heap, sys>>
                 ELSE /\ mbox' = [mbox EXCEPT ![q] = Append(@,
                                   IF t.ev = NoneT THEN GlaTimed(t)
                                   ELSE [k |-> "event", type |-> t.ev, content |-> t.msg,
                                         ref |-> t.ref, nm |-> t.nm])]
                      \* the answer to an asynchronous cancel that came too
                      \* late is a step of its own (Forget)
                      /\ sys'  = [sys EXCEPT
                                    !.timers = (@ \ {t}) \cup
                                      (IF t.ack # NoProc THEN {[t EXCEPT !.done = TRUE]} ELSE {}),
                                    !.fired[Counter(t)] = @ + 1]
                      /\ last' = [act |-> "fire", p |-> q, in |-> <<>>,
                                  out |-> <<"timer", t.msg>>, loc |-> ""]
                      /\ UNCHANGED <<status, st, frame, result, refc, heap, halt>>

(* The message of a timer that has fired arrives (see Fire). *)
Land(t) ==
  /\ halt = <<>> /\ t.fly
  /\ LET q   == ResAt(t.ref[1], t.to)
         lst == [act |-> "fire", p |-> t.ref[1], in |-> <<>>,
                 out |-> <<IF q = NoProc \/ ~Alive(q) THEN "timer_dropped" ELSE "timer", t.msg>>,
                 loc |-> ""]
     IN  IF q # NoProc /\ Alive(q) /\ Len(mbox[q]) >= MaxMailbox
         THEN Halt(<<"overflow", "mailbox", q>>, lst) /\ UNCHANGED <<heap, sys>>
         ELSE /\ mbox' = IF q = NoProc \/ ~Alive(q) THEN mbox
                         ELSE [mbox EXCEPT ![q] = Append(@, GlaTimed(t))]
              /\ sys' = [sys EXCEPT !.timers = @ \ {t}]
              /\ last' = lst
              /\ UNCHANGED <<status, st, frame, result, refc, heap, halt>>

(* The alias of a message that has not been seen has ended: the message   *)
(* is lost. (Or the receiver gets to a receive first, and keeps it.)       *)
(* Seen: what is in the mailbox whenever the process goes on from a wait   *)
(* (a receive, a call's reply, a start's answer, a server's next message): *)
(* the BEAM takes in a process's signals before it looks for a match.      *)
(* The DOWN message of a monitor of a process that was already gone. It    *)
(* does not arrive with the call: on the BEAM                              *)
(*   r = monitor(process, Dead), receive {'DOWN', r, ...} after 0 -> none  *)
(* gives none nearly always, and demonitor(r, [info]) right after the      *)
(* call is true. It arrives before time passes, and does not wait for what *)
(* is on its way between nodes (step 126).                                 *)
(* (A pid of another node is not here: its request is a signal to that     *)
(* node and the noproc one on its way back, step 120, FarPid.)             *)
\* (async_signals: only the signals of the process that was gone are ahead of
\* it, or of anybody of the node where the monitor is of a name. It does not
\* wait for others that never stop sending: step 216)
GlaOthersSignal(m, d) == d[4] # "link" /\ (IF IsPid(m.obj) THEN PidOf(m.obj) # d[3] ELSE OnWire(d))
LateDown(m) ==
  /\ halt = <<>> /\ m.of = NoProc /\ Alive(m.by)
  /\ (~RemoteAddress(m.by, m.obj) \/ {NodeAt(m.by), AddrNode(m.by, m.obj)} \notin sys.connecting) /\ (IF GlaAsyncSignals THEN ~\E d \in HardDoom : d[1] = m.by /\ ~GlaOthersSignal(m, d) ELSE \A d \in HardDoom : OnWire(d))
  /\ LET lst == [act |-> "late", p |-> m.by, in |-> <<>>,
                 out |-> <<"down", TAtom("noproc")>>, loc |-> ""]
     IN  IF Len(mbox[m.by]) >= MaxMailbox
         THEN Halt(<<"overflow", "mailbox", m.by>>, lst) /\ UNCHANGED <<heap, sys>>
         ELSE /\ mbox' = [mbox EXCEPT ![m.by] =
                            Append(@, DownMsg(m.ref, m.obj, TAtom("noproc")))]
              /\ sys' = [sys EXCEPT !.mons = @ \ {m},
                                    !.als = {a \in @ : a.ref # m.ref \/ a.mode # "demonitor"}]
              /\ last' = lst
              /\ UNCHANGED <<status, st, frame, result, refc, heap, halt>>

Unseen(m) == "al" \in DOMAIN m /\ AliasOf(m.al) = NoProc
AliasDrop(p) ==
  /\ mbox[p] # <<>> /\ \E i \in 1..Len(mbox[p]) : Unseen(mbox[p][i])
  /\ mbox' = [mbox EXCEPT ![p] = SelectSeq(@, LAMBDA m : ~Unseen(m))]
  /\ last' = [act |-> "late", p |-> p, in |-> <<>>, out |-> <<"alias_dropped">>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, result, refc, heap, sys, halt>>

(* A pg scope learns that a member has ended by a monitor of its own, some *)
(* time after the death: until then the member is still listed.            *)
PgMail(r) ==
  /\ mbox' = r.mb
  /\ halt' = IF r.over = <<>> THEN <<>> ELSE <<"overflow", "mailbox", r.over[1]>>

PgForget(e) ==
  /\ halt = <<>> /\ Calm /\ ~Alive(e[3])
  /\ sys' = [sys EXCEPT !.pg = PgPack(@ \ {e})]
  /\ PgMail(PgNotify(SysOk(True, sys, mbox), e[1], "leave", e[2], <<TPid(e[3])>>))
  /\ last' = [act |-> "bury", p |-> e[3], in |-> <<>>, out |-> <<"signals", 0>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, result, refc, heap>>

\* A remote decision can still be lost until the answer arrives.
\* After that, Disconnect leaves the answer for its caller.
GlAdvance(x) ==
  /\ halt = <<>> /\ x.phase # "done" /\ Alive(x.by)
  /\ LET sent == x.phase = "sent"
         d == GlDecide(x.by, x.id, x.site, x.op)
         next == IF sent THEN [x EXCEPT !.ok = d.ok,
                            !.phase = IF x.site = NodeAt(x.by) THEN "done" ELSE "reply"]
                 ELSE [x EXCEPT !.phase = "done"]
     IN /\ sys' = [sys EXCEPT !.glCalls = (@ \ {x}) \cup {next}, !.gl = IF sent THEN d.locks ELSE @]
        /\ last' = [act |-> IF sent THEN "gl_decide" ELSE "gl_arrive", p |-> x.by,
                    in |-> x.site, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>

\* A node's global_name_server releases a remote holder's lock when it
\* processes the monitor notification from the lost connection.
GlForget(e) ==
  /\ halt = <<>> /\ e.gone
  /\ sys' = [sys EXCEPT !.gl = @ \ {e}]
  /\ last' = [act |-> "gl_down", p |-> e.pid, in |-> <<>>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>

(* A registry hears of the end of a process that had keys in it some time  *)
(* after the death (an EXIT message to the registry's process): until then *)
(* lookup/2, keys/2 and count/1 still show the entries.                    *)
RgForget(e) ==
  /\ halt = <<>> /\ Calm /\ ~Alive(e.pid)
  /\ sys' = [sys EXCEPT !.rg = RgPack({x \in @ : x.reg # e.reg \/ x.pid # e.pid}),
                       !.rgp = RgPack({x \in @ : x.reg # e.reg \/ x.pid # e.pid})]
  /\ last' = [act |-> "bury", p |-> e.pid, in |-> <<>>, out |-> <<"signals", 0>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>

(* A timer cancelled asynchronously: it did not fire after all, or it did   *)
(* and the answer to the cancel says so.                                   *)
Forget(t) ==
  /\ halt = <<>> /\ t.gone
  /\ LET lst == [act |-> "fire", p |-> t.ref[1], in |-> <<>>,
                 out |-> <<IF t.done THEN "timer_late" ELSE "timer_cancelled", t.msg>>, loc |-> ""]
     IN  IF AckFull(t) THEN Halt(<<"overflow", "mailbox", t.ack>>, lst) /\ UNCHANGED <<heap, sys>>
         ELSE /\ sys'  = [sys EXCEPT !.timers = @ \ {t}]
              /\ last' = lst
              /\ mbox' = TimerAck(mbox, t, IF t.done THEN False ELSE TimeLeft(t))
              /\ UNCHANGED <<status, st, frame, result, refc, heap, halt>>

(* Time passes: the clock jumps to the next moment at which a timer is     *)
(* due. Only timers that can still fire draw it on, so time stops when     *)
(* the budgets are used up; other moments do not exist in a run.           *)
Due == {t \in sys.timers : /\ ((LET q == ResAt(t.ref[1], t.to) IN q # NoProc /\ Alive(q)) \/ NamedWait(t))
                            /\ ~t.gone /\ ~t.fly /\ ~Spent(t) /\ t.at > sys.now}
\* ... and the moments at which a receive's `after` or a call's timeout is due
WaitDue ==
  {frame[p].wait.at : p \in {p \in Procs :
     /\ Alive(p) /\ "at" \in DOMAIN frame[p].wait /\ frame[p].wait.at > sys.now
     /\ \/ Receiving(p) /\ IsInt(frame[p].wait.after)
        \/ Calling(p) /\ frame[p].wait.tmo /\ sys.ctmo < MaxCallTimeouts
        \/ Starting(p) /\ frame[p].wait.stmo /\ sys.ctmo < MaxCallTimeouts}}
Moments == {t.at : t \in Due} \cup WaitDue
(* Legitimate quiescence: nobody has anything left to do. *)
Quiet(p) ==
  \/ ~Alive(p)
  \/ p \in Clients /\ frame[p].pc = "done"
  \/ frame[p].pc = "idle" /\ mbox[p] = <<>> /\ IsServer(p)
  \/ frame[p].pc = "idle" /\ mbox[p] = <<>> /\ IsStatem(p) /\ sys.sm[p].q = <<>>
  \* a process started with spawn that waits in a receive without `after`
  \* for a message it has not got: a loop of its own that has nothing to
  \* do, as an idle server has. (The scenario's clients are the processes
  \* that have to finish.)
  \/ /\ p \in SpareSet /\ ~IsServer(p) /\ ~IsStatem(p) /\ Receiving(p)
     /\ frame[p].wait.after = TAtom("infinity") /\ RecvIdx(p) = 0
Terminal == /\ \A p \in Procs : Quiet(p)
            /\ ~LatePending

(* A run has ended: nothing is left to do and no timer can still fire (one *)
(* whose budget is used up, or is held at zero, cannot). What `finally`,   *)
(* the observation of a finished run and the checks by name look at.      *)
TimerDue == \E t \in sys.timers :
              \/ t.ack # NoProc /\ Alive(t.ack)
              \/ /\ t.fly \/ (~t.done /\ ~Spent(t) /\ ~Held(t))
                 /\ LET q == ResAt(t.ref[1], t.to) IN q # NoProc /\ Alive(q) /\ ~t.gone
\* (a registrar that waits for a lock that nobody gives back, GnStuck,
\* stays as it is)
GnReachRests ==
  \A x \in sys.gnReach :
     /\ sys.gn_held # {} /\ ~x.first /\ GnLateLocks(x.sites) /\ Alive(x.by) /\ "gn" \in DOMAIN frame[x.by].wait
     /\ GnKnownOf(sys, NodeAt(x.by)) \subseteq x.sites /\ \A m \in x.sites \ {NodeAt(x.by)} : GnUp(NodeAt(x.by), m)
\* Only the separate search for terminal observations can put these
\* discards last. In particular a quiet clock reads GnQuiet at a tick.
GlaGather == FALSE
GlaGatherOn == TRUE
GnQuiet == /\ sys.gn_abort = {} /\ sys.gnWrites = {} /\ sys.glCalls = {} /\ ~sys.gnEx.on /\ sys.gnLate = {} /\ GnReachRests /\ ~GnChanging
           \* (so do two that would exchange their names)
           /\ (\A e \in sys.conn : \/ \E d \in GnPairs(e) : d \notin sys.gnFresh
                                  \/ (sys.gn_held # {} /\ GnLateLocks(UNION {GnUpGroup(gla_n) : gla_n \in e})))
           /\ (\A e \in sys.gn : ~e.gone /\ Alive(e.pid))
           /\ (GlaGather \/ (sys.gn_in = {} /\ sys.gn_ack = {} /\ sys.gn_cancel = {}))
           /\ ~\E d \in sys.gn_dial : GnIsThird(d)
           /\ (sys.gn_quit # {} => ~\E d \in sys.gnFresh : GnHalfOpen(d) /\ ~GnLateLocks({d[2]} \cup GnUpGroup(d[1])))
Ended == GnQuiet /\ Terminal /\ Settled /\ ~TimerDue /\ (\A e \in sys.gl : ~e.gone) /\ (\A q \in DOMAIN pgNet : PgIdle(q))
         \* (a registry and a pg scope have heard of every death: RgForget, PgForget)
         /\ (\A e \in sys.rgp : Alive(e.pid)) /\ (\A e \in sys.pg : Alive(e[3]))

(* Explicit self-loop so that TLC's deadlock check reports only states     *)
(* that are stuck without being finished or halted.                        *)
Stutter == ((Terminal /\ Settled) \/ halt # <<>>) /\ UNCHANGED vars

(* The timer budget is used up while a timer for a live process is still   *)
(* pending: behaviours in which it fires are not explored.                 *)
LiveTimer(t) == LET q == ResAt(t.ref[1], t.to) IN q # NoProc /\ Alive(q) /\ ~t.gone
BudgetOut == \E t \in sys.timers : LiveTimer(t) /\ Spent(t) /\ ~Held(t) /\ ~t.fly
(* The same for calls: the budget of timeouts is used up while a call with *)
(* a timeout waits. (With a budget of zero calls are assumed to wait.)     *)
CallOut == /\ MaxCallTimeouts > 0 /\ sys.ctmo >= MaxCallTimeouts
           /\ \E p \in Procs : Alive(p) /\ ((Calling(p) /\ frame[p].wait.tmo)
                                          \/ (Starting(p) /\ frame[p].wait.stmo))

(* No action of a process, signal or timer is enabled. (The guards of the  *)
(* actions above, repeated: ENABLED would evaluate every step twice.)      *)
CanStep(p) ==
  /\ Alive(p)
  /\ \/ frame[p].pc \notin {"idle", "done", "exited", "smflush"} /\ ~frame[p].wait.w
     \/ IsServer(p) /\ frame[p].pc = "idle" /\ mbox[p] # <<>>
     \/ GnRunnable(p) \/ NodeWait(p)
     \/ Starting(p) /\ (StartIdx(p) > 0 \/ ~Alive(frame[p].wait.to))
     \/ Calling(p) /\ (ReplyIdx(p) > 0 \/ CallGone(p))
     \/ Calling(p) /\ frame[p].wait.tmo /\ sys.ctmo < MaxCallTimeouts
        /\ (GlaClock => frame[p].wait.at <= sys.now)
     \/ Starting(p) /\ frame[p].wait.stmo /\ StartIdx(p) = 0 /\ Alive(frame[p].wait.to)
        /\ sys.ctmo < MaxCallTimeouts /\ (GlaClock => frame[p].wait.at <= sys.now)
     \/ Receiving(p) /\ (RecvIdx(p) > 0 \/
                          (frame[p].wait.after # TAtom("infinity")
                           /\ (GlaClock => frame[p].wait.at <= sys.now)))
     \/ IsStatem(p) /\ frame[p].pc = "idle" /\ (sys.sm[p].q # <<>> \/ mbox[p] # <<>>)
     \/ frame[p].pc = "smflush"
GlaNextMoment(gla_times) == CHOOSE n \in gla_times : \A m \in gla_times : n <= m
Tick ==
  /\ GlaClock /\ halt = <<>> /\ GlaTimePasses /\ ~LatePending /\ Moments # {}
  \* clock: :quiet -- code takes no time: the clock moves only when no
  \* process can take a step and no timer that is due is waiting
  \* (Written as a value compared with TRUE: as a part of the action, an
  \* implication with a quantifier under it, TLC took time exponential in
  \* the number of processes to evaluate it.)
  /\ (IF GlaClockQuiet
      THEN (\A p \in Procs : ~CanStep(p))
           /\ (\A t \in sys.timers : ~t.fly /\ (NamedWait(t) \/ (LiveTimer(t) /\ (Spent(t) \/ t.at > sys.now))))
           \* (a registry and a pg scope hear of a death in no time too)
           /\ (GnQuiet \/ (sys.gnResolver.worker # NoProc /\ Alive(sys.gnResolver.worker)))
           /\ (\A e \in sys.gl : ~e.gone)
           /\ (\A q \in DOMAIN pgNet : PgIdle(q))
           /\ (\A e \in sys.rgp : Alive(e.pid)) /\ (\A e \in sys.pg : Alive(e[3]))
      ELSE TRUE) = TRUE
  \* Bind the minimum once for the bound, the new clock and the trace.
  /\ \E next \in {GlaNextMoment(Moments)} :
     LET who  == CHOOSE p \in Procs : TRUE
         lst  == [act |-> "tick", p |-> who, in |-> <<>>, out |-> <<"time", next>>, loc |-> ""]
     IN  IF next > MaxInt
         THEN Halt(<<"overflow", "clock", who>>, lst) /\ UNCHANGED <<heap, sys>>
         ELSE /\ sys' = [sys EXCEPT !.now = next]
              /\ last' = lst
              /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>

Stuck ==
  /\ Settled
  \* A caller waiting for gl_reply cannot step, but GlAdvance can.
  /\ ~\E x \in sys.glCalls : x.phase # "done" /\ Alive(x.by)
  /\ \A p \in Procs : ~CanStep(p)
  /\ \A t \in sys.timers : ~t.fly /\ (NamedWait(t) \/ (LiveTimer(t) /\ (Spent(t) \/ (t.ref[2] = -9 /\ mbox[t.ref[1]] # <<>>))))
  /\ ~(GlaClock /\ Moments # {})
                           \* (a timer that is dead or cancelled can still be dropped)

(* Stuck with the budget used up: a process may be waiting for a timer     *)
(* that would have fired. That is a limit of the exploration, neither a    *)
(* deadlock nor a finished run, and it ends the check as inconclusive.     *)
TimerStall ==
  /\ halt = <<>> /\ BudgetOut /\ ~Terminal /\ (Stuck = TRUE)
  /\ Halt(<<"cutoff", "timers", sys.fired["any"]>>,
          [act |-> "stall", p |-> NoProc, in |-> <<>>, out |-> <<"timers", sys.fired["any"]>>,
           loc |-> ""])
  /\ UNCHANGED <<heap, sys>>
CallStall ==
  /\ halt = <<>> /\ CallOut /\ ~BudgetOut /\ ~Terminal /\ (Stuck = TRUE)
  /\ Halt(<<"cutoff", "calls", sys.ctmo>>,
          [act |-> "stall", p |-> NoProc, in |-> <<>>, out |-> <<"calls", sys.ctmo>>, loc |-> ""])
  /\ UNCHANGED <<heap, sys>>

GnUseConnects ==
  /\ halt = <<>>
  /\ \E e \in sys.connecting : sys' = Connect(sys, e)
  /\ last' = [act |-> "connect", p |-> NoProc, in |-> <<>>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>

\* A locker connects after a cut (sys.gn_dial): the one that has been told,
\* or one that was still asking for its locks when the connection went. In
\* that case the exchange had not come to the last message.
GnLockerConnects ==
  /\ halt = <<>>
  /\ \E d \in {d \in sys.gn_dial : Len(d) = 2} :
       LET e == {d[1], d[2]}
           gla_both == <<d[2], d[1]>> \in sys.gn_dial
           gla_boss == GnBoss({d[2], d[1]} \cup GnKnownOf(sys, d[2]))
       IN /\ e \notin sys.conn \cup sys.connecting
          /\ gla_both => d[1] = GnLo(e) /\ <<d[1], d[2], "gn_set">> \notin sys.gn_dial
          /\ sys' = [Connect(sys, e) EXCEPT
                       !.gn_dial = @ \ GnDialsOf(sys, e),
                       !.gnLate = IF gla_both THEN {gla_l \in @ : gla_l.kind # "gn_own" \/ {gla_l.gn_at, gla_l.from} # e} ELSE @,
                       !.gn_busy = IF gla_both THEN @ ELSE @ \cup {<<d[2], d[1], gla_boss>>}]
          /\ last' = [act |-> "connect", p |-> NoProc, in |-> IF gla_both THEN <<"gn_early">> ELSE <<"gn_locker", d[2]>>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>
\* ... or one that has its lock on a third node ("gn_third"): it deletes
\* that when its server is done.
GnThirdConnects ==
  /\ halt = <<>>
  /\ \E d \in {d \in sys.gn_dial : GnIsThird(d)} :
       /\ ~GnHeldUp(sys, d[1])
       /\ sys' = [(IF GnUp(d[1], d[2]) THEN sys ELSE Connect(sys, {d[1], d[2]})) EXCEPT !.gn_dial = @ \ {d}]
       /\ last' = [act |-> "connect", p |-> NoProc, in |-> <<"gn_third", d[1], d[2]>>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>
ConnectPending == GnUseConnects \/ GnLockerConnects \/ GnThirdConnects

GnDeliver(w) ==
  /\ halt = <<>>
  /\ \/ /\ w.todo = {} /\ w.cut = {}
        \* The registrar deletes its lock on every node it had asked, and
        \* connects for that to one that is no longer connected.
        /\ LET apart == {n \in w.asked : ~GnUp(NodeAt(w.by), n)}
               n == CHOOSE m \in apart : TRUE
           IN sys' = IF apart = {} THEN [sys EXCEPT !.gnWrites = @ \ {w}]
                     ELSE [Connect(sys, {NodeAt(w.by), n}) EXCEPT !.gnWrites = (@ \ {w}) \cup {[w EXCEPT !.asked = @ \ {n}]}]
     \/ \E site \in w.todo :
          LET rest == w.todo \ {site}
              \* The receiving name server monitors the registered pid.
              s == IF w.pid = NoProc THEN sys ELSE Dial(sys, site, NodeAt(w.pid))
          IN /\ site = NodeAt(w.by) \/ GnUp(NodeAt(w.by), site)
             /\ sys' = [s EXCEPT !.gn = GnUpdate(@, {site}, w.name, w.pid, w.method),
                                !.gnWrites = (@ \ {w}) \cup {[w EXCEPT !.todo = rest]}]
     \* The connection to a node went before its answer. The request was
     \* there or lost; or it had not been sent, and sending it connects
     \* again: the node then takes the name, or drops it at once because
     \* the registrar's lock went with the connection (insert_global_name:
     \* the name is in the table for a moment, and what the node had under
     \* it is gone).
     \/ \E site \in w.cut :
          \/ sys' = [sys EXCEPT !.gnWrites = (@ \ {w}) \cup {[w EXCEPT !.cut = @ \ {site}]}]
          \/ w.pid # NoProc /\
             sys' = [sys EXCEPT !.gnWrites = (@ \ {w}) \cup {[w EXCEPT !.cut = @ \ {site}]},
                                !.gn = {[e EXCEPT !.gone = @ \/ (e.site = site /\ e.name = w.name)] :
                                          e \in GnUpdate(@, {site}, w.name, w.pid, w.method)},
                                !.connecting = @ \cup ({{NodeAt(w.by), site}} \ sys.conn)]
          \/ sys' = [sys EXCEPT !.gnWrites = (@ \ {w}) \cup {[w EXCEPT !.cut = @ \ {site}, !.todo = @ \cup {site}]},
                                !.connecting = @ \cup ({{NodeAt(w.by), site}} \ sys.conn)]
  /\ last' = [act |-> "gn_write", p |-> w.by, in |-> <<>>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>

GnDown(e) ==
  /\ halt = <<>> /\ (e.gone \/ ~Alive(e.pid))
  /\ sys' = [sys EXCEPT !.gn = @ \ {e}]
  /\ last' = [act |-> "gn_down", p |-> e.pid, in |-> <<>>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>

\* A name server handles the nodedown of a connection (handle_nodedown):
\* the node leaves its `known`. With prevent_overlapping_partitions it
\* tells the nodes it lists that it lost the connection (lost_connection,
\* sent without connecting), unless it had asked for the removal itself.
GnNodedown ==
  /\ halt = <<>>
  /\ \E d \in sys.gnDowns :
       LET gla_n == d[1]
           gla_m == d[2]
           quiet == GnQuietDown(d)
           sure == GnKnownOf(sys, gla_n) \ {gla_m}
           maybe == {c \in GlaNodes \ ({gla_n, gla_m} \cup sure) : GnFreshAt(gla_n, c)}
       IN \* (when a connection ends the node sends the DOWN messages of
          \* the monitors over it before the nodedown messages, dist.c:
          \* the names and locks of the node that is gone are removed first)
          /\ ~\E row \in sys.gn : row.gone /\ row.site = gla_n /\ NodeAt(row.pid) = gla_m
          /\ ~\E e \in sys.gl : e.gone /\ e.site = gla_n /\ NodeAt(e.pid) = gla_m
          /\ \E extra \in (IF quiet THEN {{}} ELSE {{}, maybe}) :
            sys' = GnPack([GnToldOff(sys, gla_n, gla_m) EXCEPT !.gnDowns = @ \ {d}, !.gnKnown = @ \ {d}, !.gnRemoving = @ \ {d},
                               !.gn_busy = {gla_b \in @ : gla_b[1] # gla_m \/ gla_b[2] # gla_n},
                               \* (what was not handled by now was not there)
                               !.gnLate = {l \in @ : l.gn_at # gla_n \/ l.from # gla_m},
                               !.gnLost = IF quiet THEN @
                                          ELSE @ \cup {<<gla_n, c, gla_n, gla_m>> : c \in {x \in sure \cup extra : GnUp(gla_n, x)}}])
  /\ last' = [act |-> "gn_nodedown", p |-> NoProc, in |-> <<>>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>

\* lost_connection <<from, to, A, B>>: A lost its connection to B. The
\* receiver passes it on to the nodes it lists (on three nodes that is B,
\* which then removes A), and removes the other node if it may know it:
\* out of its `known` at once, and a remove_connection to that node,
\* which disconnects when it gets it (GnCut). The receiver's messages go
\* out in that order. A node that asked for a removal sends no report
\* when the nodedown comes.
\* The receiver may still have a nodedown of its own to handle, also of
\* the same cut: that one comes from its own node (after a DOWN for each
\* monitor over the connection), the report from another node, and real
\* servers get them in both orders (test/step155_global_races_test.exs).
GnLost ==
  /\ halt = <<>>
  /\ \E d \in sys.gnLost :
       LET x == d[2]
           r == IF x # d[4] THEN d[4] ELSE d[3]
           lst == [act |-> "gn_lost", p |-> NoProc, in |-> <<>>, out |-> <<>>, loc |-> ""]
           ex == sys.gnEx
           mine == ex.on /\ ex.edge = {x, r}
           \* x still lists r from a connection that is gone and has not
           \* handled the nodeup of the one there is: it has sent r no
           \* init_connect over it, r does not list x as pending and
           \* ignores the request to disconnect (global.erl,
           \* is_node_potentially_known). x starts again at its nodeup.
           stale == GnUp(x, r) /\ <<x, r>> \in sys.gnDowns
       IN \E k \in GnMaybe(x, r) :
            IF ~k
            THEN sys' = GnPack([sys EXCEPT !.gnLost = @ \ {d}]) /\ last' = lst /\ UNCHANGED halt
            ELSE /\ sys' = GnPack([GnToldOff(IF mine THEN GnCancel(sys) ELSE sys, x, r) EXCEPT
                              !.gnLost = (@ \ {d}) \cup (IF x # d[4] /\ GnUp(x, r) THEN {<<x, r, d[3], d[4]>>} ELSE {}),
                              !.gnKnown = @ \ {<<x, r>>}, !.gnFresh = IF stale THEN @ ELSE @ \ {<<x, r>>},
                              !.gnRemoving = @ \cup {<<x, r>>}, !.gnLate = @ \ GnOwnLate(sys, x, r),
                              !.gn_quit = @ \ {<<x, r>>}, !.gn_held = {gla_h \in @ : gla_h.gn_by # x \/ gla_h.gn_him # r},
                              !.gnCuts = IF GnUp(x, r) /\ ~stale THEN @ \cup {<<x, r, {}>>} ELSE @,
                              !.gnEx = IF ~mine THEN @ ELSE IF @.phase = "resolve" THEN GnExOff ELSE GnExDropSide(@, x)])
                 /\ last' = lst /\ UNCHANGED halt
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap>>

\* remove_connection <<from, to>> arrives: the receiver disconnects from
\* the sender if it may know it (net_kernel:async_disconnect).
GnCut ==
  /\ halt = <<>>
  /\ \E c \in sys.gnCuts :
       LET x == c[1]
           r == c[2]
           lst == [act |-> "gn_cut", p |-> NoProc, in |-> <<>>, out |-> <<>>, loc |-> ""]
       IN /\ ~\E d \in sys.gnLost : d[1] = x /\ d[2] = r
          \* (what x's processes sent before the request arrives before it)
          /\ ~\E d \in sys.doomed : /\ \/ Wire(d) /\ d[1] \in Procs /\ NodeAt(d[3]) = x
                                       \/ GnKillOver(d, {x, r})
                                    /\ d[5] < GlaGap /\ NodeAt(d[1]) = r
          \* The sender listed r on this connection, so its init_connect
          \* is ahead of the request: r lists the sender as pending by
          \* now unless it removed it itself. r's nodedown of an earlier
          \* connection is ahead of both.
          /\ <<r, x>> \notin sys.gnDowns
          /\ \E k \in {Cardinality({<<r, x>>} \cap (sys.gnKnown \cup sys.gnFresh)) = 1} :
               IF ~k THEN sys' = GnPack([sys EXCEPT !.gnCuts = @ \ {c}, !.doomed = Evened(@, x, r)]) /\ last' = lst /\ UNCHANGED halt
               \* (r's own nodedown of x, which it removed: nothing to do)
               \* (unless a message of x is ahead of it, GnLateCut)
               ELSE /\ sys' = LET gla_s == CutLink({x, r}, r)
                                  gla_more == {<<r, x>> : gla_l \in {gla_l \in gla_s.gnLate : gla_l.gn_at = r /\ gla_l.from = x}}
                              IN GnPack([gla_s EXCEPT !.gnKnown = @ \ {<<r, x>>}, !.gnDowns = (@ \ {<<r, x>>}) \cup gla_more,
                                               !.gnRemoving = (@ \ {<<r, x>>}) \cup gla_more])
                    /\ last' = lst /\ UNCHANGED halt
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap>>

GnPartition == GnNodedown \/ GnLost \/ GnCut

\* A registrar whose name server lists a node that is not connected: the
\* lock request connects to it (gen_server:multi_call monitors the name
\* server there), and the registration goes to the nodes of the list
\* the registrar got, also when the name server has dropped one since.
\* A list that has grown since is asked for again (lock_on_known_nodes).
GnReach ==
  /\ halt = <<>>
  /\ \/ \E p \in Procs :
          LET gla_n == NodeAt(p)
          IN /\ Alive(p) /\ "gn" \in DOMAIN frame[p].wait
             /\ GnWriter(p, frame[p].wait.gn, frame[p].wait.args)
             /\ GnReachOf(p) = {}
             /\ \E m \in GnKnownOf(sys, gla_n) : ~GnUp(gla_n, m)
             /\ ~\E m \in GlaNodes \ {gla_n} : GnUp(gla_n, m) /\ <<gla_n, m>> \in sys.gnDowns
             /\ sys' = [sys EXCEPT !.gnReach = GnReleased(@, GnGroup(gla_n)) \cup
                                      {[by |-> p, sites |-> GnGroup(gla_n),
                                        first |-> /\ GnBoss(GnGroup(gla_n)) = gla_n
                                                  /\ \A w \in sys.gnWrites : w.held \cap GnGroup(gla_n) = {}
                                                  /\ \A x \in sys.gnReach : x.sites \cap GnGroup(gla_n) = {}
                                                  /\ ~(sys.gnEx.on /\ (sys.gnEx.ga \cup sys.gnEx.gb) \cap GnGroup(gla_n) # {})
                                                  /\ ~GnLateLocks(GnGroup(gla_n))]},
                                   !.connecting = @ \cup {{gla_n, m} : m \in {x \in GnKnownOf(sys, gla_n) : ~GnUp(gla_n, x)}}]
     \/ \E r \in sys.gnReach :
          /\ \/ ~Alive(r.by) \/ "gn" \notin DOMAIN frame[r.by].wait
             \/ ~(GnKnownOf(sys, NodeAt(r.by)) \subseteq r.sites)
          /\ sys' = [sys EXCEPT !.gnReach = @ \ {r}]
     \* (the connection went again: no answer from that node, which is
     \* as good as its lock, or the next request connects once more. The
     \* requests of one registration are not counted: every cut that is
     \* not a program's own comes from a report of a lost connection,
     \* and those are handled once by each node.)
     \/ \E r \in sys.gnReach : \E m \in r.sites \ {NodeAt(r.by)} :
          /\ ~GnUp(NodeAt(r.by), m) /\ {NodeAt(r.by), m} \notin sys.connecting
          /\ \/ sys' = [sys EXCEPT !.gnReach = (@ \ {r}) \cup {[r EXCEPT !.sites = @ \ {m}]}]
             \/ sys' = [sys EXCEPT !.connecting = @ \cup {{NodeAt(r.by), m}}]
  /\ last' = [act |-> "gn_reach", p |-> NoProc, in |-> <<>>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt>>

\* Two nodes that have a new connection exchange their names. Each side
\* locks the nodes it lists; a third node that neither lists takes no
\* part. The two name lists are those of the two nodes. A name that both
\* have for different pids is resolved, on the smaller node. Then every
\* node of both sides applies the same operations and takes the nodes of
\* the other side into its `known`: the two nodes by themselves
\* (resolved), a node that one of them lists when that one has done so
\* (new_nodes), each at its own moment. A reader of one node can so
\* still have the old names when another node has the new ones.
\* Connections that are missing are made after that (sync_others), and
\* a pid that a node gets a name for is monitored from there.
GnRow(site, name) == {e \in sys.gn : e.site = site /\ e.name = name}
\* nobody has global's lock on one of these nodes
GnFree(sites) ==
  /\ ~GnLateLocks(sites)
  /\ ~(sys.gnEx.on /\ (sys.gnEx.ga \cup sys.gnEx.gb) \cap sites # {})
  /\ \A w \in sys.gnWrites : w.held \cap sites = {}
  /\ ~\E x \in sys.gnReach : x.first /\ NodeAt(x.by) \in sites
                             /\ Alive(x.by) /\ "gn" \in DOMAIN frame[x.by].wait
GnReady(e) ==
  /\ e \in sys.conn
  /\ \A d \in GnPairs(e) : d \in sys.gnFresh /\ d \notin sys.gnDowns
  /\ ~\E l \in sys.gnLate : {l.gn_at, l.from} = e
  /\ ~\E gla_b \in sys.gn_busy : gla_b[1] \in e
  /\ ~\E gla_b \in sys.gn_dial : GnIsThird(gla_b) /\ gla_b[1] \in e
  /\ ~GnLateLocks(UNION {GnUpGroup(n) : n \in e})
  /\ \A w \in sys.gnWrites : w.held \cap UNION {GnUpGroup(n) : n \in e} = {}
  /\ ~\E x \in sys.gnReach : x.first /\ NodeAt(x.by) \in UNION {GnUpGroup(n) : n \in e}
                             /\ Alive(x.by) /\ "gn" \in DOMAIN frame[x.by].wait
  \* (the DOWN of a name of the other node, from the old connection, is
  \* in the mailbox before the nodeup of the new one)
  /\ \A row \in sys.gn : ~(row.gone /\ row.site \in e /\ NodeAt(row.pid) \in e)
GnExNew(e) == [GnExOff EXCEPT !.on = TRUE, !.edge = e, !.phase = "resolve",
                              !.ga = GnUpGroup(GnLo(e)), !.gb = GnUpGroup(GnHi(e))]
GnReconcile(ex) ==
  LET a == GnLo(ex.edge)
      b == GnHi(ex.edge)
      done == {d.name : d \in ex.dec}
      clashes == {n \in {e.name : e \in {x \in sys.gn : x.site = a}} :
                    n \notin done /\ \E x \in GnRow(a, n) : \E y \in GnRow(b, n) : x.pid # y.pid}
      \* (a name both have for one pid is in neither's operations)
      names == {n \in {e.name : e \in {x \in sys.gn : x.site \in ex.edge}} :
                  n \in done \/ ~\E x \in GnRow(a, n) : \E y \in GnRow(b, n) : x.pid = y.pid}
      op(n) == IF n \in done THEN CHOOSE d \in ex.dec : d.name = n
               ELSE LET r == CHOOSE e \in GnRow(a, n) \cup GnRow(b, n) : TRUE
                    IN [name |-> n, pid |-> r.pid, method |-> r.method]
      lst == [act |-> "gn_sync", p |-> NoProc, in |-> <<>>, out |-> <<>>, loc |-> ""]
      reach == GnReleased(sys.gnReach, ex.ga \cup ex.gb)
  IN IF clashes = {}
     THEN /\ sys' = [sys EXCEPT !.gnReach = reach, !.gn_dial = GnNotIts(@, ex.edge),
                                !.gnEx = [ex EXCEPT !.phase = "apply", !.ops = {op(n) : n \in names},
                                                 !.todo = ex.ga \cup ex.gb,
                                                 !.adda = {b} \cup GnKnownOf(sys, b),
                                                 !.addb = {a} \cup GnKnownOf(sys, a)]]
          /\ last' = lst /\ UNCHANGED <<halt, mbox, status, frame>>
     ELSE \E n \in clashes :
       LET lo == CHOOSE e \in GnRow(a, n) : TRUE
           hi == CHOOSE e \in GnRow(b, n) : TRUE
           custom == IsFun(Elem(lo.method, 1))
           m == IF custom THEN FunMFA(Elem(lo.method, 1)).v ELSE lo.method
           method == IF IsTup(m, 3) THEN TTup(<<Elem(m, 1), Elem(m, 2)>>) ELSE m
           notify == method = TTup(<<TAtom("global"), TAtom("random_notify_name")>>)
           both == method = TTup(<<TAtom("global"), TAtom("notify_all_name")>>)
           win == IF TermLess(NodeAt(hi.pid), NodeAt(lo.pid)) THEN hi ELSE lo
           lose == IF win = lo THEN hi ELSE lo
           \* (GnCalled)
           gla_from == IF lose = lo /\ (NodeAt(lo.pid) = a \/ NodeAt(win.pid) # a) THEN lose.pid ELSE win.pid
           msg(other) == Info(TTup(<<TAtom("global_name_conflict"), n, TPid(other)>>))
           deliveries == IF both THEN <<<<hi.pid, msg(lo.pid)>>, <<lo.pid, msg(hi.pid)>>>>
                         ELSE IF notify THEN <<<<lose.pid, Info(TTup(<<TAtom("global_name_conflict"), n>>))>>>>
                         ELSE <<>>
           sent == EnqSeq(mbox, deliveries)
           decided == [name |-> n, pid |-> IF both THEN NoProc ELSE win.pid, method |-> win.method]
       IN \* (two pids of one node under one name: which of them the
          \* resolver is given first has not been compared with OTP)
          IF NodeAt(hi.pid) = NodeAt(lo.pid)
          THEN Halt(<<"unsupported", "a global name conflict between two processes of one node is not modelled">>, lst) /\ UNCHANGED sys
          ELSE IF method # GnDefault /\ ~notify /\ ~both
          THEN IF FreeSpares = {} THEN Halt(<<"overflow", "spawn", lo.pid>>, lst) /\ UNCHANGED sys
               ELSE LET q == FirstSpare
                        gla_job == [worker |-> q, name |-> n, lo |-> lo, hi |-> hi]
                        env == [f |-> Elem(lo.method, 2), args |-> <<n, TPid(hi.pid), TPid(lo.pid)>>]
                    IN /\ sys' = [sys EXCEPT !.gnReach = reach, !.gn_dial = GnNotIts(@, ex.edge), !.gnResolver = gla_job, !.gnEx = ex, !.place[q] = NodeAt(lo.pid)]
                       /\ status' = [status EXCEPT ![q] = [alive |-> TRUE]]
                       /\ frame' = [frame EXCEPT ![q] = [pc |-> "gla_resolver", env |-> env, wait |-> NoWait, ctx |-> [k |-> "script"]]]
                       /\ last' = [lst EXCEPT !.act = "gn_resolve"]
                       /\ UNCHANGED <<mbox, halt>>
          ELSE IF sent.over # <<>> THEN Halt(<<"overflow", "mailbox", sent.over[1]>>, lst) /\ UNCHANGED sys
          ELSE /\ sys' = [sys EXCEPT !.gnReach = reach, !.gn_dial = GnNotIts(@, ex.edge), !.gnEx = [ex EXCEPT !.dec = @ \cup {decided}],
                           !.doomed = IF method = GnDefault THEN @ \cup {Signal(gla_from, lose.pid, TAtom("kill"), "gnexit")} ELSE @]
               /\ last' = lst /\ mbox' = sent.mb /\ UNCHANGED <<halt, status, frame>>

GnUnlock ==
  /\ sys' = [sys EXCEPT !.gnEx = GnExOff]
  /\ last' = [act |-> "gn_sync", p |-> NoProc, in |-> <<"unlock">>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<halt, mbox, status, frame>>

\* new_nodes from the node e to the node x, which lists e
GnNews(kind, e, x, ops, add) ==
  [kind |-> kind, gn_at |-> x, from |-> e, ops |-> ops, gn_add |-> add \ {x},
   gn_locks |-> IF kind = "gn_told" THEN {x} ELSE {}]

\* The end s of an exchange takes the nodes `add` of the other side, and
\* ends the session it has with any of them (cancel_resolved_locker). The
\* answer to its first message of that session can be on its way
\* (sys.gn_ack, <<s, m>>: from m to s). It then belongs to no session, s
\* begins anew (restart_connect) and forgets for that the names and locks
\* of m's processes (delete_node_resources). It tells m to cancel
\* (sys.gn_cancel, <<m, s>>), where the same happens unless the in_sync
\* from s came first. Each lists the other by then, or is told soon, so
\* there is no new session and nobody sends the names again. (Only where
\* there is something to forget; rows: the names that are there now, and
\* ops: those that m may still have to apply.)
GnOf(rows, gla_at, gla_home) == {r \in rows : r.site = gla_at /\ r.pid # NoProc /\ NodeAt(r.pid) = gla_home}
GnForgets(rows, ops, s, m) ==
  \/ GnOf(rows, s, m) # {} \/ GnOf(rows, m, s) # {} \/ GnOf(sys.gl, s, m) # {} \/ GnOf(sys.gl, m, s) # {}
  \/ \E o \in ops : o.pid # NoProc /\ NodeAt(o.pid) = s
GnAcks(s, add, rows, ops) ==
  {<<s, m>> : m \in {m \in (IF GlaGlobal THEN add ELSE {}) : GnUp(s, m) /\ <<s, m>> \in sys.gnFresh /\ <<s, m>> \notin sys.gnKnown
                                 /\ <<s, m>> \notin sys.gnDowns /\ GnForgets(rows, ops, s, m)}}
\* A late message that changes nothing (the steps "gn_none" of GnErase and
\* GnInSync) goes when a run could end with it, or the clock move: only
\* GnQuiet waits for it to go, and what can happen without it can happen
\* while it is there. So it need not go sooner, which would be one more
\* state for each moment (docs/STEP41.md, step 186). Each part here is a
\* step that is possible for certain, and that GnQuiet waits for. (gla_soon:
\* at any moment after all, in a random search, which has no states to
\* save. Its runs are then the ones that a seed gave before.)
GnNoneDue == /\ sys.connecting = {} /\ sys.gnLost = {} /\ sys.gnDowns = {} /\ sys.gnWrites = {}
             /\ ~(sys.gnEx.on /\ sys.gnEx.phase = "unlock")
             /\ \A gla_e \in sys.gn : ~gla_e.gone
\* (an IF: of a disjunction TLC makes a step for each part that is true)
\* In outcomes.cfg, leave every gn_none until the end. Pending messages
\* are sets. A step that takes a message can take it from a superset,
\* and all insertions and deletions preserve inclusion. Only GnQuiet
\* needs emptiness. Ended without that test implies GnNoneDue, so all
\* the extra messages can go then, one by one, without changing any
\* observation. Keep the alternatives that use the messages throughout.
GnGoes(gla_soon) == IF gla_soon THEN TRUE ELSE ~GlaGather /\ GnNoneDue
GnSays(gla_act, gla_in) == last' = [act |-> gla_act, p |-> NoProc, in |-> gla_in, out |-> <<>>, loc |-> ""]
GnErase(gla_soon) ==
  LET gone(d) == [sys EXCEPT !.gn = @ \ GnOf(@, d[1], d[2]), !.gl = @ \ GnOf(@, d[1], d[2])]
      \* Without a name or lock to erase, this is another silent
      \* discard unless it leaves a new cancel for the other end.
      \* (Below an IF, and not ~GlaGather \/ ...: of that TLC makes a step
      \* for each part that is true, and the seed of a random search then
      \* gives other runs.)
      gla_erases(d) == GnOf(sys.gn, d[1], d[2]) # {} \/ GnOf(sys.gl, d[1], d[2]) # {}
  IN /\ \/ \E d \in sys.gn_ack :
              \* (it came before the names)
              \/ GnGoes(gla_soon) /\ sys' = [sys EXCEPT !.gn_ack = @ \ {d}] /\ GnSays("gn_erase", <<"gn_none", d[1], d[2]>>)
              \/ /\ IF GlaGather /\ <<d[2], d[1]>> \in sys.gn_cancel /\ ~gla_erases(d) THEN FALSE ELSE TRUE
                 /\ sys' = [gone(d) EXCEPT !.gn_ack = @ \ {d}, !.gn_cancel = @ \cup {<<d[2], d[1]>>}]
                 /\ GnSays("gn_erase", <<"gn_erased", d[1], d[2]>>)
        \/ \E d \in sys.gn_cancel :
              \/ GnGoes(gla_soon) /\ sys' = [sys EXCEPT !.gn_cancel = @ \ {d}] /\ GnSays("gn_erase", <<"gn_none", d[1], d[2]>>)
              \/ /\ IF GlaGather /\ ~gla_erases(d) THEN FALSE ELSE TRUE
                 /\ sys' = [gone(d) EXCEPT !.gn_cancel = @ \ {d}]
                 /\ GnSays("gn_erase", <<"gn_erased", d[1], d[2]>>)
     /\ UNCHANGED <<mbox, status, frame, halt>>

\* An in_sync of sys.gn_in is handled, or has been (where it changed
\* nothing) or is lost. The receiver ends its session with the sender. When
\* the sender's answer comes after that, the receiver tells it to cancel,
\* and the new session of the sender gets no answer: neither has a
\* session that can go on.
GnInSync(gla_soon) ==
  /\ \E d \in sys.gn_in :
       LET gla_back == <<d[2], d[1]>>
           done == [sys EXCEPT !.gn_in = @ \ {d}]
       IN \/ GnGoes(gla_soon) /\ sys' = done /\ GnSays("gn_insync", <<"gn_none", d[2], d[1]>>)
          \/ /\ GnUp(d[1], d[2]) /\ gla_back \in sys.gnFresh /\ gla_back \notin sys.gnDowns \cup sys.gnKnown
             /\ ~(sys.gnEx.on /\ sys.gnEx.edge = {d[1], d[2]})
             /\ \E gla_also \in {{}, {d} \cap (sys.gnFresh \ sys.gnKnown)} :
                  sys' = GnPack([done EXCEPT !.gnFresh = @ \ ({gla_back} \cup gla_also), !.gn_quit = @ \cup {gla_back},
                                          \* (a locker that waits for the sender goes on)
                                          !.gn_held = {gla_h \in @ : <<gla_h.gn_by, gla_h.gn_him>> # gla_back}])
             /\ GnSays("gn_insync", <<"gn_ended", d[2], d[1]>>)
  /\ UNCHANGED <<mbox, status, frame, halt>>
\* The locker of the sender locks, and waits for an answer.
GnStuck ==
  /\ \E d \in sys.gnFresh :
       LET sites == {d[2]} \cup GnUpGroup(d[1])
       IN /\ GnHalfOpen(d) /\ GnFree(sites) /\ ~\E gla_b \in sys.gn_busy : gla_b[1] = d[1]
          /\ sys' = [sys EXCEPT !.gn_held = @ \cup {[gn_by |-> d[1], gn_him |-> d[2], gn_sites |-> sites]},
                                !.gnReach = GnReleased(@, sites)]
          /\ GnSays("gn_stuck", <<d[1], d[2]>>)
  /\ UNCHANGED <<mbox, status, frame, halt>>

\* The node s applies the operations of the exchange.
GnApplyAt(s) ==
  LET ex == sys.gnEx
      a == GnLo(ex.edge)
      b == GnHi(ex.edge)
      inA == s \in ex.ga
      inB == s \in ex.gb
      add == ((IF inA THEN ex.adda ELSE {}) \cup (IF inB THEN ex.addb ELSE {})) \ {s}
      keep(e) == e.site # s \/ ~\E o \in ex.ops : o.name = e.name /\ o.pid # e.pid
      new == {o \in ex.ops : o.pid # NoProc /\ ~\E e \in sys.gn : e.site = s /\ e.name = o.name /\ e.pid = o.pid}
      rows == {e \in sys.gn : keep(e)} \cup
                {[site |-> s, name |-> o.name, pid |-> o.pid, method |-> o.method, gone |-> FALSE] : o \in new}
      \* (a node that s no longer lists gets no new_nodes from it; one
      \* that it lists with the connection gone, or with its nodedown
      \* not handled, gets it over a new connection: late)
      mine == IF s = a THEN ex.ga \ {a} ELSE IF s = b THEN ex.gb \ {b} ELSE {}
      other == IF s = a THEN ex.gb ELSE ex.ga
      far == IF s \in ex.edge THEN {x \in GnKnownOf(sys, s) \ ex.edge : ~GnUp(s, x) \/ <<s, x>> \in sys.gnDowns} ELSE {}
      out == {x \in mine : <<s, x>> \notin sys.gnKnown} \cup far
      todo == (ex.todo \ {s}) \ (out \ other)
      late == {GnNews("gn_new", s, x, ex.ops, IF s = a THEN ex.adda ELSE ex.addb) : x \in far}
      next == GnExDone(IF s = a THEN [ex EXCEPT !.todo = todo, !.ga = @ \ out]
                       ELSE IF s = b THEN [ex EXCEPT !.todo = todo, !.gb = @ \ out]
                       ELSE [ex EXCEPT !.todo = todo])
      dials == {m \in add \cup far \cup {NodeAt(o.pid) : o \in new} : m # s /\ ~GnUp(s, m)}
      lst == [act |-> "gn_apply", p |-> NoProc, in |-> <<s>>, out |-> <<>>, loc |-> ""]
  IN /\ s \in ex.edge \/ (inA /\ a \notin ex.todo) \/ (inB /\ b \notin ex.todo)
     \* (a waits for the resolver it has called, and the others for a)
     /\ ~\E d \in sys.doomed : GnCalled(ex, d)
     \* (the resolver's exit signal is sent before its node's answer: it
     \* is at a node before that node, or one told by the resolver's
     \* node, applies the operations)
     /\ (s \in ex.edge \/ inA) => ~\E d \in sys.doomed : d[4] = "gnexit" /\ NodeAt(d[1]) = s
     /\ sys' = GnPack([sys EXCEPT !.gn = rows, !.gnEx = next, !.gnLate = @ \cup late,
                           !.gn_in = @ \cup {<<s, m>> : m \in {m \in GnAdds(ex, s) :
                                          GlaGlobal /\ m \notin todo /\ (<<m, s>> \notin sys.gnKnown \/ <<m, s>> \in sys.gnDowns)
                                          /\ (s \in ex.edge \/ <<s, m>> \notin sys.gnKnown)}},
                           !.gn_ack = @ \cup (IF s \in ex.edge THEN GnAcks(s, GnAdds(ex, s), rows, ex.ops) ELSE {}),
                           !.gnKnown = @ \cup {<<s, m>> : m \in add},
                           !.gnFresh = @ \ {<<s, m>> : m \in add},
                           !.connecting = @ \cup {{s, m} : m \in dials}])
     /\ last' = lst
     /\ UNCHANGED <<mbox, status, frame, halt>>

\* A message of sys.gnLate is handled. new_nodes over a new connection:
\* the node takes the other side's nodes into its `known`. The lock of the
\* exchange went with the old connection, so a name of the operations is
\* dropped (insert_global_name, lock_still_set), unless global's lock was
\* taken and given back there since: then it is kept. (A name that is
\* dropped was in the table for a moment, where a process could read it,
\* and takes with it what the node had under the name.) From OTP 29 on
\* the DOWN that ends the lock overtakes the message ("gn_cut"): dropped
\* too. An end that has `resolved` holds the lock itself, and a node that
\* it tells still has it.
\* A name that is taken is monitored, which connects to its node, also
\* where the node had the same process under the name (ins_name).
GnApplyLate(l) ==
  LET x == l.gn_at
      e == l.from
      gla_own == l.kind = "gn_own"
      behind == l.kind \in {"gn_own", "gn_cut"}
      dropped == l.kind \in {"gn_new", "gn_cut"}
      rows(gone) == {r \in sys.gn : r.site # x \/ ~\E o \in l.ops : o.name = r.name} \cup
                      {[site |-> x, name |-> o.name, pid |-> o.pid, method |-> o.method, gone |-> gone] :
                         o \in {o \in l.ops : o.pid # NoProc}}
      \* (whom this end tells: all it lists, some over a new connection)
      gla_tells == IF gla_own THEN GnKnownOf(sys, x) \ {e} ELSE {}
      far == {y \in gla_tells : ~GnUp(x, y) \/ <<x, y>> \in sys.gnDowns}
      news == {GnNews(IF y \in far THEN "gn_new" ELSE "gn_told", x, y, l.ops, l.gn_add) : y \in gla_tells}
      \* (an end tells the nodes of the other side that it is in sync with
      \* them, and connects for that; not the other end itself)
      dials(pids) == {m \in (IF gla_own THEN l.gn_add \ {e} ELSE l.gn_add) \cup far \cup pids : m # x /\ ~GnUp(x, m)}
      \* (the connection to e that may be there again has its nodeup, and
      \* so its exchange, behind the nodedown)
      base(gone, pids) == GnPack([(IF gla_own THEN GnToldOff(sys, x, e) ELSE sys) EXCEPT !.gn = rows(gone), !.gnLate = (@ \ {l}) \cup news,
                                      !.gnKnown = @ \cup {<<x, m>> : m \in l.gn_add},
                                      !.gnFresh = @ \ {<<x, m>> : m \in l.gn_add \ {e}},
                                      !.gn_in = @ \cup {<<x, m>> : m \in {m \in l.gn_add \ {x, e} : GlaGlobal /\ (gla_own \/ <<x, m>> \notin sys.gnKnown)}},
                                      !.gn_ack = @ \cup (IF gla_own THEN GnAcks(x, l.gn_add \ {x, e}, rows(gone), l.ops) ELSE {}),
                                      !.connecting = @ \cup {{x, m} : m \in dials(pids)}])
  IN /\ IF behind THEN <<x, e>> \in sys.gnDowns ELSE GnUp(e, x) /\ <<x, e>> \notin sys.gnDowns
     /\ l.kind # "gn_new" => ~\E d \in sys.doomed : d[4] = "gnexit" /\ NodeAt(d[1]) = x
     /\ \/ dropped /\ sys' = base(TRUE, {})
        \/ sys' = base(FALSE, {NodeAt(o.pid) : o \in {o \in l.ops : o.pid # NoProc}})
     /\ last' = [act |-> "gn_apply", p |-> NoProc, in |-> IF gla_own THEN <<x, "late">> ELSE <<x>>, out |-> <<>>, loc |-> ""]
     /\ UNCHANGED <<mbox, status, frame, halt>>

GnExchange(gla_soon) ==
  /\ halt = <<>>
  /\ IF sys.gnEx.on
     THEN \/ sys.gnEx.phase = "resolve" /\ sys.gnResolver.worker = NoProc /\ GnReconcile(sys.gnEx)
          \/ sys.gnEx.phase = "apply" /\ \E s \in sys.gnEx.todo : GnApplyAt(s)
          \/ sys.gnEx.phase = "unlock" /\ GnUnlock
          \/ \E l \in sys.gnLate : GnApplyLate(l)
          \/ GnInSync(gla_soon) \/ GnStuck \/ GnErase(gla_soon)
     ELSE \/ \E e \in AllLinks : GnReady(e) /\ GnReconcile(GnExNew(e))
          \/ \E l \in sys.gnLate : GnApplyLate(l)
          \/ GnInSync(gla_soon) \/ GnStuck \/ GnErase(gla_soon)
  /\ UNCHANGED <<st, result, refc, heap>>

\* Cancellation is a signal, not a rollback. A local callback may
\* already have returned when it arrives. A later resolver has a fresh
\* pid even if the name and both nodes are the same.
GnAbort ==
  /\ halt = <<>>
  /\ \E q \in sys.gn_abort :
       /\ sys' = [sys EXCEPT !.gn_abort = @ \ {q}]
       /\ status' = IF Alive(q) THEN [status EXCEPT ![q] = [alive |-> FALSE, reason |-> TAtom("killed"), lc |-> TRUE]] ELSE status
       /\ frame' = IF Alive(q) THEN [frame EXCEPT ![q] = DeadFrame] ELSE frame
       /\ mbox' = IF Alive(q) THEN [mbox EXCEPT ![q] = <<>>] ELSE mbox
       /\ last' = [act |-> "gn_abort", p |-> q, in |-> <<>>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<halt, st, result, refc, heap>>

GnAnswer ==
  /\ halt = <<>> /\ sys.gnResolver.worker # NoProc
  /\ LET gla_job == sys.gnResolver
         q == gla_job.worker
         picked == IF status[q].reason = TAtom("normal") THEN result[q] ELSE TPid(gla_job.hi.pid)
         row == IF picked = TPid(gla_job.lo.pid) THEN gla_job.lo ELSE gla_job.hi
         decided == [name |-> gla_job.name, method |-> row.method,
                     pid |-> IF picked \in {TPid(gla_job.lo.pid), TPid(gla_job.hi.pid)} THEN row.pid ELSE NoProc]
     IN /\ ~Alive(q)
        /\ sys' = [sys EXCEPT !.gnResolver = [worker |-> NoProc],
                   !.gnEx = IF @.on THEN [@ EXCEPT !.dec = @ \cup {decided}] ELSE @]
        /\ last' = [act |-> "gn_resolved", p |-> q, in |-> <<>>, out |-> <<>>, loc |-> ""]
  /\ UNCHANGED <<status, frame, mbox, halt, st, result, refc, heap>>

GnResolved == GnAnswer \/ GnAbort

(* A node stops, and starts again under its name.                          *)
(*                                                                         *)
(* A process of another node asks for it (GlaPlus.Node.stop/1, start/1)    *)
(* and waits until it has happened. The stop is the end of the node with   *)
(* no notice (the node is halted: no terminate/2 runs, nothing is flushed):*)
(*   - every link of the node goes. Monitors and links to its processes    *)
(*     end with noconnection, the subscribers of monitor_nodes on the      *)
(*     nodes it was connected to and the node monitors are told nodedown;  *)
(*   - its processes end, with no signal of their own (the reason          *)
(*     $nodedown is the model's; nobody is told it);                       *)
(*   - what the node had is gone: names, tables, persistent_term, timers,  *)
(*     aliases, pg scopes and their members, node monitors, subscriptions; *)
(*   - what was on its way to it is lost, and so are the messages and the  *)
(*     requests on their way from it.                                      *)
(* With async_signals one of its processes can have ended with its news    *)
(* not sent yet (a process that is not buried): nobody hears of that       *)
(* death, the monitors and links of other nodes end with noconnection as   *)
(* for one that lived.                                                     *)
(* While it is down nothing connects to it (Dial, Apart): a message is     *)
(* lost, a monitor and a link end with noconnection, Node.connect/1 is     *)
(* false. The start makes the processes the scenario lists for that start  *)
(* of the node (restart:, GlaBoots); they are new processes, and a pid of  *)
(* the node as it was names a process that is gone. No link comes back by  *)
(* itself.                                                                 *)
NodeDown(p) ==
  /\ NodeWait(p) /\ frame[p].wait.gn = "node_stop"
  /\ LET gla_n == frame[p].wait.args[1]
         gla_gone == {q \in Procs : sys.place[q] = gla_n /\ ~Unborn(q)}
         gla_ended == {q \in gla_gone : Alive(q)}
         gla_all == {e \in AllLinks : gla_n \in e}
         \* (a monitor of a process that was gone already has no answer yet)
         gla_mons == {m \in sys.mons : m.by \notin gla_gone /\
                        (m.of \in gla_gone \/ (m.of = NoProc /\ RemoteAddress(m.by, m.obj) /\ AddrNode(m.by, m.obj) = gla_n))}
         gla_links == {l \in sys.links : l \cap gla_gone # {}}
         \* (what is on its way to a name of the node is lost; a monitor of
         \* one, or its noproc on its way back, is noconnection)
         gla_named == {d \in sys.doomed : Len(d) = 7 /\ sys.place[d[1]] = gla_n}
         gla_back == {d \in sys.doomed : Len(d) = 6 /\ sys.place[d[3]] = gla_n}
         gla_down == {<<m.by, DownMsg(m.ref, m.obj, TAtom("noconnection")), IF m.of = NoProc THEN m.by ELSE m.of, "cutdown", 1>> : m \in gla_mons}
                       \cup {<<d[3], DownMsg(RefOf(d[2]), d[6], TAtom("noconnection")), d[1], "cutdown", 1>> :
                               d \in {e \in gla_named : Watching(e) /\ e[3] \notin gla_gone}}
                       \cup {<<d[1], DownMsg(RefOf(Elem(d[2].msg, 2)), d[6], TAtom("noconnection")), d[3], "cutdown", 1>> : d \in gla_back}
                       \* (the halves of links, as in Disconnect)
                       \cup {HalfLost(h) : h \in {h \in sys.flk : h[2] \in gla_gone /\ h[1] \notin gla_gone /\ Alive(h[1])}}
         gla_news == UNION {NodeNews("nodedown", e) \cup NodeDowns(e) : e \in gla_all \cap sys.conn}
                       \cup UNION {NodeDowns(e) : e \in gla_all \ sys.conn}
         lst == [act |-> "node_down", p |-> p, in |-> <<>>,
                 out |-> <<"node_down", gla_n, TList(NodeSeq({TPid(q) : q \in gla_ended}))>>, loc |-> ""]
     IN IF sys.gn # {} \/ sys.gl # {} \/ sys.gnWrites # {} \/ sys.glCalls # {} \/ sys.gn_abort # {} \/ sys.gnResolver.worker # NoProc
        THEN Halt(<<"unsupported", "a node that stops while :global has names or locks is not modelled">>, lst) /\ UNCHANGED <<heap, sys>>
        ELSE /\ status' = [q \in Procs |-> IF q \in gla_ended THEN [alive |-> FALSE, reason |-> TAtom("$nodedown"), lc |-> TRUE] ELSE status[q]]
             \* (what a process that had finished returned is still known)
             /\ frame' = [q \in Procs |-> IF q \in gla_ended /\ frame[q].pc # "done" THEN DeadFrame ELSE frame[q]]
             /\ mbox' = [q \in Procs |-> IF q \in gla_gone THEN <<>> ELSE mbox[q]]
             /\ heap' = [q \in Procs |-> IF q \in gla_gone THEN EmptyHeap ELSE heap[q]]
             /\ sys' = [sys EXCEPT
                          !.conn = @ \ gla_all, !.connecting = @ \ gla_all, !.down = @ \cup {gla_n},
                          \* Only two nodes can share names here. Discard any
                          \* exchange still in flight when the peer stops.
                          !.gnKnown = {}, !.gnFresh = {}, !.gnDowns = {}, !.gnEx = GnExOff, !.gnLate = {}, !.gnReach = {},
                          !.gn_in = {}, !.gn_quit = {}, !.gn_held = {}, !.gn_ack = {}, !.gn_cancel = {}, !.gn_dial = {}, !.gn_busy = {},
                          \* (a new VM counts its unique integers from the start)
                          !.uniq[gla_n] = 0,
                          !.nmon = {sub \in @ : sub[1] \notin gla_gone},
                          !.nodemon = {x \in @ : x[1] \notin gla_gone /\ x[2] # gla_n},
                          !.mons = {m \in @ : m \notin gla_mons /\ m.by \notin gla_gone /\ m.of \notin gla_gone},
                          !.links = @ \ gla_links,
                          !.flk = {h \in @ : h[1] \notin gla_gone},
                          !.trap = @ \ gla_gone,
                          !.timers = {t \in @ : t.ref[1] \notin gla_gone},
                          !.reg = {e \in @ : e[2] \notin gla_gone},
                          !.als = {a \in @ : a.ref[1] \notin gla_gone},
                          !.pt = {e \in @ : e[1][1] # gla_n},
                          !.pgWatch = {w \in @ : w.by \notin gla_gone /\ w.scope \notin gla_gone},
                          !.pgs = {e \in @ : e[2] \notin gla_gone},
                          !.pg = PgPack({e \in @ : e[1] \notin gla_gone /\ e[3] \notin gla_gone}),
                          !.ldr = {e \in @ : e[1] \notin gla_gone},
                          !.atag = {r \in @ : r[1] \notin gla_gone},
                          !.mtag = {e \in @ : e[1][1] \notin gla_gone},
                          \* (not a worker that had ended: RpcExit still has to know that
                          \* its reason is how it returned. One that ran is Downed.)
                          !.rpcw = @ \ gla_ended,
                          !.cnt = {c \in @ : c.ref[1] \notin gla_gone},
                          !.sm = [q \in Procs |-> IF q \in gla_gone THEN [q |-> <<>>, post |-> <<>>] ELSE @[q]],
                          \* (the news of a death on the node that is on its way from it is
                          \* lost with the link, as in Disconnect: noconnection)
                          !.doomed = {IF FarNews(d) /\ d[4] = "down" /\ d[3] \in gla_gone THEN FarCut(d) ELSE d :
                                        d \in {d \in @ \ (gla_named \cup gla_back) : d[1] \notin gla_gone /\ ~(d[3] \in gla_gone /\ WireOnly(d))}}
                                       \cup gla_down \cup {d \in gla_news : d[1] \notin gla_gone}]
             /\ last' = lst
             /\ UNCHANGED <<st, result, refc, halt>>

NodeUp(p) ==
  /\ halt = <<>> /\ NodeWait(p) /\ frame[p].wait.gn = "node_start"
  /\ LET gla_n == frame[p].wait.args[1]
         gla_k == sys.boots[gla_n] + 1
         gla_new == IF gla_k > Len(GlaBoots[gla_n]) THEN {} ELSE GlaBoots[gla_n][gla_k]
         lst == [act |-> "node_up", p |-> p, in |-> <<>>,
                 out |-> <<"node_up", gla_n, TList(NodeSeq({TPid(q) : q \in gla_new}))>>, loc |-> ""]
     IN /\ gla_n \in sys.down
        /\ IF gla_k > Len(GlaBoots[gla_n])
           THEN Halt(<<"unsupported", "a node is started more often than restart: has entries for it">>, lst) /\ UNCHANGED <<heap, sys>>
           ELSE /\ status' = [q \in Procs |-> IF q \in gla_new THEN [alive |-> TRUE] ELSE status[q]]
                /\ frame' = [q \in Procs |-> IF q \in gla_new THEN InitFrame(q) ELSE frame[q]]
                /\ sys' = [sys EXCEPT !.down = @ \ {gla_n}, !.boots[gla_n] = gla_k]
                /\ last' = lst
                /\ UNCHANGED <<st, mbox, result, refc, heap, halt>>

(* node_steps: a step that goes before all others.                         *)
(*                                                                         *)
(* In a state where a process has such a step, that step is the only one   *)
(* taken (KernelStep); the others are taken from the state it leads to.    *)
(* That loses no run when the step t commutes with every step x that the   *)
(* model with the steps apart can take before it: then a run x1 .. xk t is *)
(* the run t x1 .. xk, with the same steps of every process in the same    *)
(* order and the same state at the end.                                    *)
(*                                                                         *)
(* GlaWakes(p): a sleep whose time has come ends. The step changes p's     *)
(* frame and nothing else, and no message can end the sleep instead, so it *)
(* commutes with everything (the clock does not move while p can do it).   *)
(*                                                                         *)
(* GlaKind(p) > 0: p goes on with code C that ends in E, with GlaAlone(p).  *)
(* C reads p's own heap and, of what others can change, the tables, names  *)
(* and processes of p's node, which stand still (GlaAlone). E is one of:   *)
(*   a call of the kernel that is for p or for p's node:                   *)
(*     make_ref           the counter of p's references;                   *)
(*     unique_int         the counter of p's node;                         *)
(*     pt_get, pt_put, pt_erase   the persistent terms of p's node;        *)
(*     whereis            (of an atom or a pid) the names of p's node;     *)
(*     flag               whether p traps exits, which a signal on its way *)
(*                        to p would read: GlaAlone says there is none;    *)
(*     group_leader       p's own;                                         *)
(*     send_after, start_timer   a new timer, whose reference nobody has;  *)
(*   the start of a sleep: p's frame;                                      *)
(*   the return of a callback of a GenServer with noreply: p's frame and   *)
(*     state and its idle timer (nothing ends p before it, GlaAlone, so    *)
(*     the state a dead server is left with is the same).                  *)
(* None of these is read or written by a step of another node or by the    *)
(* kernel's own actions, and none of those can end p, wake a process of    *)
(* p's node or change what C reads (a process that has died and whose      *)
(* tables, links and monitors are not dealt with yet keeps every process   *)
(* from running, Calm, so Bury comes first as it does with the steps       *)
(* apart; and no node stops, GlaNodeStepsOk). Not in the list, because    *)
(* another node                                                            *)
(* can tell: register and unregister (a message to {name, node} is lost or *)
(* not), Node.list/0 and what makes or takes a link, monitors,             *)
(* cancel_timer (the timer may fire), spawn and start (the order of the    *)
(* pids), alive?, every send, and the first step of a callback (it takes   *)
(* the message). With GlaFarSteps some of these are first too: see there.  *)
(*                                                                         *)
(* A row of such steps (no other step between them) has to be finite: as   *)
(* long as it lasts no other process runs, a message on its way does not   *)
(* arrive, and what it leads to (a crash, another end) is not visited. A   *)
(* row that comes back to a state never ends, and neither does one in which*)
(* every state is new (found in a review: a process that starts a timer    *)
(* or makes a reference for ever). So every call of the kernel in the      *)
(* list above, a sleep with no clock, and the end of a sleep of no time    *)
(* under the clock (step 131) is counted in gla_turn (GlaRound,            *)
(* GlaWakeKind), and after GlaMaxTurn of them one state is taken with all  *)
(* its steps. A return and the start of a sleep under the clock are not    *)
(* counted: the server takes its next message with all others, and a sleep *)
(* of some time ends when time has passed, which is no such step. See      *)
(* GlaFarSteps for the whole argument, with the steps that were added      *)
(* there.                                                                  *)
(*                                                                         *)
(* NOT taken first: a receive with `after 0` that has nothing to take      *)
(* (step 110 had it so, as GlaTimesOut, with GlaAlone(p); withdrawn). It   *)
(* does not commute with the arrival of a message the receive accepts, and *)
(* the argument given for it was that the arrival can be put before the    *)
(* step G that ends in the receive. It cannot where G read something that  *)
(* a process of p's node changed after the read and before it went quiet:  *)
(* GlaAlone holds now and did not hold while G ran. Alice reads her links  *)
(* and waits with `after 0`; Bob, linked to her, ends; Carol on another    *)
(* node hears of Bob's end and sends to Alice. Alice with the link and the *)
(* message is a run, and with the timeout first it was not one             *)
(* (test/step110_node_steps_test.exs, "linked").                           *)
GlaMaxTurn == 16
GlaLocalOps == {"make_ref", "unique_int", "pt_get", "pt_put", "pt_erase", "whereis_a", "whereis_g",
                "flag", "group_leader", "send_after", "start_timer"}
GlaRound(o) == \/ o.tag = "sys"
               \/ o.tag = "recv" /\ ~GlaClock
GlaWakes(p) ==
  /\ Alive(p) /\ Calm /\ Receiving(p) /\ MailboxReady(p)
  /\ frame[p].pc \in GlaSleepSegs /\ IsInt(frame[p].wait.after)
  /\ GlaClock => frame[p].wait.at <= sys.now
  /\ \A a \in sys.als : a.ref[1] # p
GlaLocalEnd(p, o, ctx) ==
  /\ "h" \in DOMAIN o /\ o.h.out = <<>>
  /\ \/ /\ o.tag = "sys" /\ o.op \in GlaLocalOps
        /\ o.op = "whereis_g" => (Len(o.args) >= 1 /\ (IsAtom(o.args[1]) \/ IsPid(o.args[1])))
        /\ LET r == SysCall(p, o.op, o.args, mbox, o.loc)
           IN r.kind = "ok" /\ r.born = NoProc /\ ~r.hold /\ r.over = <<>>
     \/ o.tag = "recv" /\ o.k \in GlaSleepSegs
     \/ /\ o.tag = "ret" /\ ctx.k \in {"call", "cast", "info", "cont"}
        /\ \/ IsTagged(o.val, 2, "noreply")
           \/ IsTagged(o.val, 3, "noreply") /\ ExtraOk(Elem(o.val, 3))
(* GlaDozes (step 110): the start of a sleep goes first also where another *)
(* process of p's node can run (an idle server is no GlaAsleep, and with   *)
(* one on the node a client that goes to sleep is never alone). The step t *)
(* is H C E: p goes on (it takes no message), C is code that sends nothing *)
(* and leaves p's dictionary and tables as they are, E is the receive that *)
(* takes no message, for a time that has not come. t writes p's frame and  *)
(* nothing else, and nothing reads the frame of another process but the    *)
(* clock, which waits for p (CanStep), and the predicates here. What is    *)
(* not known from the state is what C read: pure code reads HeapOf (who is *)
(* alive, the names, the registries, which tables there are and whose,     *)
(* which nodes are linked), and a step x of any process taken before t in  *)
(* the model with the steps apart can change that: there t is another step *)
(* than the one taken here. That is not assumed away; it is looked for.    *)
(* gla_doze notes p with the frame it had and what the step came to, until *)
(* the clock moves (t is before that in every run: time passes only when   *)
(* nobody can take a step). GlaDozeOk, an invariant like GlaNodeStepsOk,   *)
(* works the step out again from the noted frame in every state: where it  *)
(* comes to something else, or p has ended, the check is done again with   *)
(* the steps apart.                                                        *)
(*   - A run x1 .. xk t with the steps apart, where the step from the      *)
(*     noted frame comes to the same after every xi, is t x1 .. xk: no xi  *)
(*     reads p's frame, and t gives what it gave.                          *)
(*   - A run in which it comes to something else after xi (i the least):   *)
(*     x1 .. xi can be taken after t (they do not read what t wrote). The  *)
(*     search after t leaves out no order of them but for the steps z that *)
(*     go first, and those change nothing HeapOf shows another process (a  *)
(*     z that would change which tables there are is not first while a     *)
(*     process is noted: GlaKindOf). So the state after xi that is visited *)
(*     has what xi changed, the step from the noted frame comes to         *)
(*     something else there, and GlaDozeOk fails.                          *)
(* NOT taken first this way: a step that ends in anything but such a sleep *)
(* (what a call of the kernel writes, another process of the node can      *)
(* read, and a read leaves nothing in the state to tell it by); a step     *)
(* that wrote the dictionary or a table; a sleep whose time has come;      *)
(* a receive with `after 0` (it reads the mailbox, which a process of the  *)
(* node can send to); anything with tables that are shared, or no quiet clock.      *)
(* What the argument rests on beside the above: that HeapOf is all that    *)
(* pure code reads (the generated Step is a function of the process, its   *)
(* frame and that heap, and of no variable).                               *)
GlaAloneBut(p) ==
  /\ GlaNodeSteps /\ p \in DOMAIN sys.place
  /\ GlaClock /\ GlaClockQuiet /\ ~GlaSharedEts
GlaTabNames(gla_tabs) == {<<t, gla_tabs[t].owner>> : t \in DOMAIN gla_tabs}
GlaDozeEnd(p, o) ==
  /\ "h" \in DOMAIN o /\ o.h.out = <<>> /\ o.h.uses = 0
  /\ o.tag = "recv" /\ o.k \in GlaSleepSegs
  /\ o.after = TAtom("infinity") \/ (IsInt(o.after) /\ o.after.i > 0)
  /\ Filed(p, o.h) = heap
\* what the step of p from the frame f comes to, if it is such a sleep
GlaDozeSeen(p, f) ==
  CHOOSE v \in {IF Len(gla_s.stk) <= MaxStack /\ GlaDozeEnd(p, gla_s.o)
                THEN <<[x \in DOMAIN gla_s.o \ {"h"} |-> gla_s.o[x]], gla_s.stk>> ELSE <<>> :
                  gla_s \in {Settle(p, Via5(Step, p, f.pc, f.env,
                                            IF "timedout" \in DOMAIN f.wait
                                            THEN TAtom("$timeout") ELSE TAtom("ok"),
                                            HeapOf(p)), StackOf(f.ctx))}} : TRUE
GlaDozeOk == \A e \in gla_doze : Alive(e[1]) /\ GlaDozeSeen(e[1], e[2]) = e[3]
(* GlaFarSteps (step 127): more steps go first, with GlaAlone(p). Write t  *)
(* for the step, t = H C E as above: H goes on or takes a message, C is    *)
(* code (what GlaAlone says of it stands), E is how it ends.               *)
(*                                                                         *)
(*   H: p takes the oldest message as an idle GenServer (Receive; a cast   *)
(*   or an info), or the first one its receive accepts (Recv). Others put  *)
(*   messages behind the last one (Reap, ReapNamed, Fire, LateDown), and   *)
(*   that changes neither which one is taken nor what is left. A message   *)
(*   for p that is still on its way comes behind the one that is taken, in *)
(*   every run in which that one is in the mailbox first. Not taken first: *)
(*   the giving up of a receive (below), and messages that are requests of *)
(*   gen_server's or sys's (GlaKindTaken).                                 *)
(*                                                                         *)
(*   E is one of those above, or                                           *)
(*     recv        any receive begins (the sleeps did). p's frame is       *)
(*                 written and nothing else: p has no alias (GlaAlone), so *)
(*                 AliasSeen changes nothing, and the clock stands still.  *)
(*                 What the receive then does is not taken first unless it *)
(*                 takes a message.                                        *)
(*     GlaFarSend  a message to a pid or a name of another node to which   *)
(*                 there is a link. It writes p's frame and one entry of   *)
(*                 sys.doomed (or none, for a pid that is known to be      *)
(*                 gone). The entry can arrive at any moment from then on, *)
(*                 as in the run in which it is sent later.                *)
(*     GlaFarLook  Node.list/0 and monitor_nodes, with a link to every     *)
(*                 other node: they read and write what only a link that   *)
(*                 comes or goes reads or writes (sys.conn, sys.nmon).     *)
(*                 Only with three nodes: on two the notes it needs        *)
(*                 (gla_far.look) made more states than it saved.          *)
(*                                                                         *)
(* GlaFarSend against a step x that the model with the steps apart can     *)
(* take before it:                                                         *)
(*   - x makes, delivers or drops entries of other senders: another line   *)
(*     (the positions are per sender and receiver, `before` is per sender, *)
(*     and the sender is p, which stands still).                           *)
(*   - x delivers an earlier entry of p: the new one has its place behind  *)
(*     it, and Passed moves it up (and its `before`). The same entry as    *)
(*     when it is made after x.                                            *)
(*   - x is a step of the receiver, its death or its burial: they do not   *)
(*     read the entry. An entry for a process that is gone has no effect   *)
(*     when it arrives, and leaves with the burial, where a message sent   *)
(*     later is not made or arrives for nobody.                            *)
(*   - x gives or takes a name: that is read when the entry arrives. Only  *)
(*     the carrier is chosen when the entry is made, and it can be another *)
(*     process than it would be after x. It is of the same node (GlaFarSend*)
(*     asks for one that is there from the start), and position and        *)
(*     `before` say the same for either: behind all that p sent to that    *)
(*     node before, ahead of all it sends later. So the states differ in   *)
(*     how the order is written and in no step that can be taken.          *)
(*   - x is a Bury or a LateDown: they do not wait for what is on its way  *)
(*     between nodes (OnWire). The clock does not move before t: p can     *)
(*     take a step.                                                        *)
(*   - x is an arrival of something else than a message: a monitor request *)
(*     is in p's line and in `before` like a message, also one for a pid,  *)
(*     and reads the receiver and not the entries behind it. A request for *)
(*     a link, the end of one, its exit signal (ReapLink, "farexit") and   *)
(*     the signal of Process.exit/2 ("exit") are in no run that counts:    *)
(*     link/1 gives the caller its half in the same step, and              *)
(*     GlaNodeLinksOk fails in the state it leads to, as GlaNodeStepsOk    *)
(*     does after Process.exit/2, and neither call goes first.             *)
(* Three kinds of x do not commute with it.                                *)
(*   - A link goes (Disconnect; a node that stops is in GlaNodeStepsOk).   *)
(*     Sent before, the message can be lost; sent after, it makes the link *)
(*     again (also a message for a process that is gone does) or is not    *)
(*     sent. The same for GlaFarLook.                                      *)
(*   - A timer that is due fires, a pg scope or a registry hears of a      *)
(*     death (GlaSettles). Until step 216 these waited until nothing was   *)
(*     on its way, and the entry would have had to arrive first. They do   *)
(*     not wait now and commute with the send; the guard was kept, which   *)
(*     costs a second search at times and loses nothing.                   *)
(*   - A monitor of a name that nobody has arrives (step 196): the noproc  *)
(*     has its place behind what the carrier has sent (ReapNamed), and a   *)
(*     message of the carrier that is sent first is ahead of it.           *)
(* So GlaFarSend is not taken first where GlaSettles holds already, and    *)
(* GlaFarNext looks at every step for these kinds. GlaFarOk fails        *)
(* (gla_far.bad) after a step                                              *)
(*   - in which a link goes that a message of another process than         *)
(*     the one that cuts it is on its way over;                            *)
(*   - in which any link goes while another process is in                  *)
(*     gla_far.look: a process that has looked (GlaFarLook), or whose      *)
(*     message made no entry or left sys.doomed in another way than        *)
(*     by arriving (a burial), in this moment of the clock. A message      *)
(*     sent behind that would still have made the link again, and the      *)
(*     state no longer shows it, so it is noted;                           *)
(*   - after which GlaSettles holds and did not before, with messages      *)
(*     between nodes on their way. A timer does not count for the          *)
(*     only process with such messages when that process started it:       *)
(*     it is behind its message in every run.                              *)
(*   - that makes such a noproc.                                           *)
(* The runner then does the check again with GlaFarSteps FALSE. Whether a  *)
(* message on its way was sent first is not noted (it was at first, and    *)
(* the notes alone made a fifth more states in a scenario of two nodes):   *)
(* so the check is also done again for some runs that were in order.       *)
(*   Why that finds every such run: let x1 .. xk t be one, xk the first x  *)
(* of these kinds. None of x1 .. xk needs the entry gone but for           *)
(* GlaSettles' own, so they can be taken after t too, with every arrival   *)
(* still open. So the state before xk with the entry on its way (or p      *)
(* noted) is visited, and xk is taken from it. If xk can be taken only     *)
(* after the entry has arrived, it is behind t in every run.               *)
(*   A row of steps that go first (no other step between them) must be     *)
(* finite: nothing else is taken while it lasts. It is not enough that it  *)
(* does not come back to a state: a row in which each step makes a state   *)
(* that is new would never end either. A step that goes first is counted   *)
(* in gla_turn (kinds 2 and 5; one state in GlaMaxTurn of them is taken    *)
(* with all its steps, which ends the row) or is one of these, of which    *)
(* there are finitely many between two counted ones:                       *)
(*   - it takes a message: a mailbox is shorter, and no step that goes     *)
(*     first puts a message into a mailbox (a send inside the node does    *)
(*     not go first; Reap, Fire and LateDown are not such steps);          *)
(*   - it sends to another node and an entry of sys.doomed is made         *)
(*     (WaitMail), which no step that goes first takes out again. The      *)
(*     entries for one receiver are bounded by MaxMailbox: the send over   *)
(*     the bound stops the check (and the runner does it again with the    *)
(*     steps apart, below);                                                *)
(*   - the start of a sleep or of a receive under the clock: p's frame     *)
(*     waits, and the next step of p in the row takes a message or ends    *)
(*     the sleep, which is counted if it was of no time. The time of any   *)
(*     other sleep that began in the row has not come: time passes in no   *)
(*     step of a row, so each process ends one such sleep at most, from    *)
(*     before the row;                                                     *)
(*   - a return with noreply: the server is idle, and its next step in the *)
(*     row takes a message.                                                *)
(* So a row has at most GlaMaxTurn counted steps, finitely many others     *)
(* between them, and an end. (What a segment works out by itself, without  *)
(* a step, is TLC's evaluation and in no row: a loop there that never ends *)
(* does not end with the steps apart either.)                              *)
(*   Before that make_ref, unique_int, send_after and start_timer were not *)
(* counted, because a counter that is higher makes every state of the row  *)
(* new. The states were new and the row had no end: a process that starts  *)
(* a timer for ever kept TLC in one row, and a crash that a message on its *)
(* way leads to was not found (test/node_steps_rows_test.exs).             *)
(*   Step 131: a send to a pid of another node whose process is gone makes *)
(* no entry (the message is dropped where it is sent) and was not counted: *)
(* a process that sent to such a pid for ever went first for ever, a       *)
(* message on its way to a third process never arrived, and the crash it   *)
(* led to was not found (test/step131_kernel_review_test.exs). Such a send *)
(* is of kind 5 now, counted as a look is. It still goes first: it writes  *)
(* p's frame and nothing else. (A name of another node always has a        *)
(* carrier here, so a send to one always makes an entry.)                  *)
(*   This is an argument about the steps in the list, not a property that  *)
(* the kernel checks: a step added to the list has to be put into it, or   *)
(* counted. Counting every step that goes first would need no argument;    *)
(* it made up to 60% more states in the scenarios of step 127 (gla_turn    *)
(* is part of the state), where counting these kinds makes none.            *)
(*   What can be less than with the steps apart: a mailbox that runs over  *)
(* because its owner is slow. Those runs stop the check as inconclusive;   *)
(* where the owner goes first they are not visited, and the run they are   *)
(* the beginning of is, with the same end. And the other way round: a      *)
(* process that goes first many times can reach a bound (the mailbox of    *)
(* the receiver, an integer, the stack) or use up the time where the       *)
(* steps apart show first what another process does with a message that    *)
(* arrived meanwhile, and no bound is large enough for that. So a search   *)
(* with the steps together that stops at a bound, a budget or the time     *)
(* limit says nothing: the runner does the check again with the steps      *)
(* apart and the same bounds (Check.run_steps), and reports what that      *)
(* finds, or the stop of the first search where the second passes. The     *)
(* stop is never made a pass.                                              *)
(*   Not valid for a property of every state (the states in between are    *)
(* not visited): like the rest of node_steps the runner leaves such a      *)
(* scenario apart. This is an argument and not a proof;                    *)
(* test/step127_fewer_deliveries_test.exs compares the ends of runs.       *)
GlaSettles(S) ==
  \/ \E t \in sys.timers :
       /\ S # {t.ref[1]} /\ ~t.done /\ ~t.fly
       /\ IF IsPid(t.to) /\ PidOf(t.to) \in Procs /\ ~Alive(PidOf(t.to)) THEN t.ack # NoProc
          ELSE (GlaClock => t.at <= sys.now) /\ ~(LiveTimer(t) /\ Spent(t))
  \/ \E e \in sys.pg : ~Alive(e[3])
  \/ \E e \in sys.rgp : ~Alive(e.pid)
GlaFarSend(p, o) ==
  /\ o.tag \in {"send", "cast"} /\ ~GlaSettles({})
  /\ \/ IsPid(o.to) /\ Remote(p, PidOf(o.to))
     \/ /\ FarName(p, o.to) /\ ~GlobalName(o.to)
        /\ \E q \in Procs \ SpareSet : sys.place[q] = Elem(o.to, 2)
  /\ Linked(sys, NodeAt(p), AddrNode(p, o.to))
GlaFarLook(p, o) ==
  /\ ManyNodes /\ o.tag = "sys" /\ o.op \in {"nodes", "node_monitor"}
  /\ \A gla_n \in GlaNodes : Linked(sys, NodeAt(p), gla_n)
  /\ SysCall(p, o.op, o.args, mbox, o.loc).kind = "ok"
GlaFarEnd(p, o) ==
  /\ GlaFarSteps /\ "h" \in DOMAIN o /\ o.h.out = <<>>
  /\ GlaFarSend(p, o) \/ GlaFarLook(p, o)
GlaFarMail(gla_s) == {d \in gla_s.doomed : d[4] = "mail"}
GlaFarOf(gla_s, q) == {d \in GlaFarMail(gla_s) : d[3] = q}
GlaSenders(gla_s) == {d[3] : d \in GlaFarMail(gla_s)}
\* something waits for what is on its way between nodes
GlaHeld == GlaSettles(GlaSenders(sys))
\* (GlaCuts: the code has a call that cuts a link. Without one nobody is
\* noted in gla_far.look, and any link that goes after all, with a node
\* that stops, makes GlaFarOk fail. Links leave sys.conn in CutLink and
\* NodeDown only.)
GlaLost == ~(sys.conn \subseteq sys'.conn)
\* a step of p has ended in what another node is told ("sent", "look")
GlaFarNext(p, o) ==
  IF ~GlaFarSteps \/ sys'.now # sys.now THEN GlaNoFar
  ELSE [look |-> IF ~GlaCuts THEN {}
                 ELSE gla_far.look \cup (IF o = "look" THEN {p} ELSE {})
                      \cup (IF o = "sent" /\ Cardinality(GlaFarOf(sys', p)) <= Cardinality(GlaFarOf(sys, p)) THEN {p} ELSE {})
                      \cup (IF last'.act = "signal" THEN {}
                            ELSE {q \in GlaSenders(sys) : Cardinality(GlaFarOf(sys', q)) < Cardinality(GlaFarOf(sys, q))}),
        bad  |-> \/ gla_far.bad
                 \/ GlaLost /\ \/ ~GlaCuts \/ gla_far.look \ {last'.p} # {}
                               \/ \E d \in GlaFarMail(sys) :
                                    d[3] # last'.p /\ Linked(sys, NodeAt(d[3]), NodeAt(d[1])) /\ ~Linked(sys', NodeAt(d[3]), NodeAt(d[1]))
                 \/ GlaFarMail(sys') # {} /\ ~GlaHeld /\ GlaHeld'
                 \/ \E d \in sys'.doomed : Len(d) = 6 /\ ~IsPid(d[6])]
GlaFarOk == ~gla_far.bad
\* 0: p has no step that goes first; 1: it has one; 2: one that can go
\* round; 3: the start of a sleep beside a process that can run
\* (GlaDozes); 4 and 5: as 1 and 2, and another node is told (GlaFarEnd).
\* A send that makes no entry in flight (~WaitMail: to a pid whose process
\* is gone) changes p's frame only and can go round: 5.
GlaKindAlone(p, gla_s, ctx) ==
  IF Len(gla_s.stk) > MaxStack \/ ~(gla_doze = {} \/ ("h" \in DOMAIN gla_s.o /\ GlaTabNames(gla_s.o.h.tabs) = GlaTabNames(HeapOf(p).tabs))) THEN 0
  ELSE IF \/ GlaLocalEnd(p, gla_s.o, ctx)
          \/ GlaFarSteps /\ gla_s.o.tag = "recv" /\ "h" \in DOMAIN gla_s.o /\ gla_s.o.h.out = <<>>
       THEN (IF GlaRound(gla_s.o) THEN 2 ELSE 1)
  ELSE IF GlaFarEnd(p, gla_s.o) THEN (IF GlaRound(gla_s.o) \/ ~WaitMail(p, gla_s.o) THEN 5 ELSE 4)
  ELSE 0
GlaKindOf(p, gla_s) ==
  IF Len(gla_s.stk) > MaxStack THEN 0
  ELSE IF GlaAlone(p) THEN GlaKindAlone(p, gla_s, frame[p].ctx)
  ELSE IF GlaAloneBut(p) /\ GlaDozeEnd(p, gla_s.o) THEN 3 ELSE 0
\* Carry the kind and a singleton containing the settled segment.
\* A wake has no segment to reuse. The pid stays first in GlaFirst's
\* tuple, so the extra field never breaks a tie between candidates.
\* ... of an idle server whose oldest message is m0 (Receive)
GlaKindTaken(p, m0) ==
  LET m == AsCall(m0)
  IN  IF FromParent(p, m0) \/ StopReq(m0) \/ SysReq(m0) \/ m.k \notin {"cast", "info"} THEN <<0, {}>>
      ELSE CHOOSE k \in {<<GlaKindAlone(p, gla_s, [k |-> m.k]), {gla_s}>> :
                            gla_s \in {Settle(p, IF m.k = "cast" THEN Via4(HandleCast, p, m.req, st[p], HeapOf(p))
                                                 ELSE Via4(HandleInfo, p, m.msg, st[p], HeapOf(p)), <<>>)}} : TRUE
\* ... of a receive that takes the message at i (Recv)
GlaKindGot(p, i) ==
  IF i = 0 THEN <<0, {}>>
  ELSE CHOOSE k \in {<<GlaKindAlone(p, gla_s, frame[p].ctx), {gla_s}>> :
                        gla_s \in {Settle(p, Via5(Step, p, frame[p].pc, frame[p].env,
                                                  TTup(<<TAtom("$msg"), AsTerm(mbox[p][i])>>), HeapOf(p)),
                                          StackOf(frame[p].ctx))}} : TRUE
GlaWakeKind(p) ==
  IF GlaWakes(p) THEN (IF GlaClock /\ frame[p].wait.after.i > 0 THEN 1 ELSE 2) ELSE 0
GlaKind(p) ==
  \* (the end of a sleep of no time is in the moment of its start: counted)
  IF GlaWakeKind(p) > 0 THEN <<GlaWakeKind(p), {}>>
  ELSE IF /\ Alive(p) /\ Calm /\ ~frame[p].wait.w
          /\ frame[p].pc \notin {"idle", "done", "exited", "smflush", "cont", "timeout_zero", "term", "smenter"}
          /\ GlaAlone(p) \/ GlaAloneBut(p)
  \* (the step is worked out once: a set of one element holds its value)
  THEN CHOOSE k \in {<<GlaKindOf(p, gla_s), {gla_s}>> :
                       gla_s \in {Settle(p, Via5(Step, p, frame[p].pc, frame[p].env,
                                                 IF "timedout" \in DOMAIN frame[p].wait
                                                 THEN TAtom("$timeout") ELSE TAtom("ok"),
                                                 HeapOf(p)), StackOf(frame[p].ctx))}} : TRUE
  ELSE IF GlaFarSteps /\ Alive(p) /\ mbox[p] # <<>> /\ Calm /\ MailboxReady(p) /\ GlaAlone(p)
  THEN (IF IsServer(p) /\ frame[p].pc = "idle" THEN GlaKindTaken(p, Head(mbox[p]))
        ELSE IF Receiving(p) THEN GlaKindGot(p, RecvIdx(p)) ELSE <<0, {}>>)
  ELSE <<0, {}>>
GlaFirst(gla_any) == {x \in {<<p>> \o GlaKind(p) : p \in Procs} : x[2] > 0}

\* The generated sets include both initial behaviours and every module
\* that can be started dynamically. No such modules means no callbacks.
GlaBehaviours == ~(Servers = {} /\ Statems = {} /\ StartMods = {} /\ StartSmMods = {})

\* A clear state has no Unburied process, hence no GlaTabsFirst.
\* Otherwise a process can step only under the async arm of CalmWith.
\* Keep the two alternatives at the end: when both apply TLC still
\* generates both successors, but evaluates the process code only once.
GlaProcessStep(p, gla_clear) ==
  \/ ~gla_clear /\ Bury(p)
  \/ /\ halt = <<>> /\ Alive(p)
     /\ (gla_clear \/ CalmWith(FALSE)) = TRUE
     /\ \/ Run(p)
        \/ GlaBehaviours /\ frame[p].pc = "idle" /\ Receive(p)
        \* gn waits also set w, like calls, receives and starts.
        \/ frame[p].wait.w /\ (Resume(p) \/ GnResume(p) \/ CallerDown(p) \/ Recv(p))
        \/ (Statems # {} \/ StartSmMods # {}) = TRUE /\ (SmStep(p) \/ SmFlush(p) \/ SmEnter(p))
        \/ MaxCallTimeouts > 0 /\ frame[p].wait.w /\ (CallTimeout(p) \/ StartTimeout(p))
        \/ GlaBehaviours /\ (Cont(p) \/ Terminate(p))
        \/ StartDone(p)
        \/ GlaBehaviours /\ frame[p].pc = "idle" /\ (ParentExit(p) \/ StopAsked(p) \/ SysAsked(p))
        \/ AliasDrop(p) \/ NodeDown(p)
     /\ (GlaAsyncSignals \/ gla_clear)
  \/ NodeUp(p)

(* The unused parameter of GlaFirst, GlaAllSteps, KernelStep and          *)
(* GlaSimNext keeps TLC from expanding the whole step at startup. For     *)
(* each definition without parameters TLC walks the text with operators   *)
(* written out to see if the definition is constant. It does not follow   *)
(* an operator given as an argument (ViaStep and Via2).                    *)
GlaAllSteps(gla_any) ==
  \/ \E gla_clear \in {NoPendingExits} : \E p \in Procs : GlaProcessStep(p, gla_clear)
  \/ \E d \in sys.doomed : Reap(d) \/ ReapNamed(d) \/ ReapRpc(d) \/ ReapLink(d)
  \/ \E m \in sys.mons : LateDown(m)
  \/ \E t \in sys.timers : Fire(t) \/ Forget(t) \/ Land(t)
  \/ \E e \in sys.pg : PgForget(e)
  \/ \E e \in sys.glCalls : GlAdvance(e)
  \/ \E e \in sys.gl : GlForget(e)
  \/ \E e \in sys.rgp : RgForget(e)
  \/ ConnectPending
  \/ \E w \in sys.gnWrites : GnDeliver(w)
  \/ GnPartition
  \/ GnReach
  \/ GnExchange(FALSE)
  \/ GnResolved
  \/ \E e \in sys.gn : GnDown(e)
  \/ Tick
  \/ TimerStall
  \/ CallStall
  \/ Stutter

GlaOrdinaryAfter ==
  /\ gla_turn' = 0
  /\ gla_far' = IF GlaFarSteps THEN GlaFarNext(NoProc, "") ELSE GlaNoFar
  /\ gla_doze' = IF gla_doze = {} \/ sys'.now = sys.now THEN gla_doze ELSE {}

KernelStep(gla_any) ==
  \E gla_c \in {IF GlaNodeSteps /\ halt = <<>> /\ gla_turn < GlaMaxTurn THEN GlaFirst(gla_any) ELSE {}} :
    IF gla_c # {}
    THEN \E x \in {CHOOSE y \in gla_c : TRUE} :
           /\ Alive(x[1]) /\ Calm
           /\ RunWith(x[1], x[3]) \/ RecvWith(x[1], x[3]) \/ ReceiveWith(x[1], x[3])
           /\ gla_far' = GlaFarNext(x[1], IF x[2] = 4 THEN "sent" ELSE IF x[2] = 5 THEN "look" ELSE "")
           /\ gla_turn' = IF x[2] \in {2, 5} THEN gla_turn + 1 ELSE gla_turn
           /\ gla_doze' = IF x[2] = 3
                          THEN gla_doze \cup {<<x[1], frame[x[1]], GlaDozeSeen(x[1], frame[x[1]])>>}
                          ELSE gla_doze
    ELSE GlaAllSteps(gla_any) /\ GlaOrdinaryAfter

\* the start or the end of a process in this step
GlaLifeAfter ==
  lifecycle' =
       IF ~GlaLifecycle THEN lifecycle
       ELSE LET born == {q \in SpareSet : ~Alive(q) /\ status'[q].alive}
                died == {q \in Procs : Alive(q) /\ ~status'[q].alive}
            IN IF born # {} THEN LET q == CHOOSE x \in born : TRUE
                                 IN Append(lifecycle, TTup(<<TAtom("start"), TPid(q), IF last'.act = "gn_resolve" THEN TAtom("global_name_server") ELSE TPid(last'.p)>>))
               ELSE IF died # {} THEN LET q == CHOOSE x \in died : TRUE
                                      IN Append(lifecycle, TTup(<<TAtom("exit"), TPid(q), status'[q].reason>>))
               ELSE lifecycle

\* What q's watchers are told of an update from another node. A watcher of
\* a group is told of that group only. The real scope sends one message
\* for each group of an update: the processes that join are in it in the
\* order they have in the group after it, those that leave in the order of
\* the call's list, or, where the scope or the link has ended, in that of
\* the group. The order of the groups is that of the keys of a map: all are
\* explored.
RECURSIVE PgTell(_, _, _, _)
PgTell(r, q, gla_what, gla_news) ==
  IF gla_news = <<>> THEN r
  ELSE PgTell(PgNotify(r, q, gla_what, Head(gla_news)[1], Head(gla_news)[2]), q, gla_what, Tail(gla_news))
PgTold(rows) == {<<g, PgSeq({e \in rows : e[2] = g})>> : g \in {e[2] : e \in rows}}

PgUp(n) == {x \in Procs : sys.place[x] = n}
PgMine(q, n) == {e \in pgNet[q].seen : sys.place[e[1]] = n}
PgLess(rows, others) == {e \in rows : ~\E f \in others : PgKey(f) = PgKey(e)}
PgTurned(rows, others) ==      \* two of a group are in another order
  \E e, f \in rows : e[2] = f[2] /\ e[4] < f[4] /\ \E x, y \in others : PgKey(x) = PgKey(e) /\ PgKey(y) = PgKey(f) /\ x[4] > y[4]
\* rows (sorted, all of one node) in front of the others, in these groups
PgFront(old, rows, gla_groups) ==
  LET others(g) == PgLess({e \in old : e[2] = g}, rows)
  IN {e \in old : e[2] \notin gla_groups} \cup
     UNION {{[e EXCEPT ![4] = Cardinality({f \in others(g) : f[4] < e[4]})] : e \in others(g)} \cup
            {[e EXCEPT ![4] = @ + Cardinality(others(g))] : e \in {e \in rows : e[2] = g}} : g \in gla_groups}

\* The members of n that a scope has of a group, and the answer with the same
\* ones: do they stay as they are, or are they replaced?
PgStays(rows, others) ==
  \A e, f \in rows : e[2] = f[2] /\ e[4] < f[4] => \E x, y \in others : PgKey(x) = PgKey(e) /\ PgKey(y) = PgKey(f) /\ x[4] < y[4]
\* Does it make a difference beside the order of these (rows, of one
\* group)? Only if members of others are in front of one of them. Ties are
\* in the order of the answer already.
PgUnsure(old, rows) ==
  /\ \E e, f \in rows : e[4] # f[4]
  /\ \E e \in rows : \E f \in PgLess({f \in old : f[2] = e[2]}, rows) : f[4] > e[4]

\* What q's scope can do next with the news of node n: a set of
\*   pg_seen, pg_hollow  what it has then
\*   pg_used             how much of the queue that takes
\*   pg_held, pg_list    as in pg_meet
\*   met                 it knows the scope of n by it
\*   pg_heard            that scope has known q's before it sent this
\*   pg_what, pg_news    the messages: "join" or "leave", <<group, list>>
\*   pg_bad              groups for want of which it ends
\*   gla_ord             the order of the pids
PgOne(q, n) == [pg_seen |-> pgNet[q].seen, pg_hollow |-> pgNet[q].pg_hollow, pg_used |-> 0, pg_held |-> {},
                pg_list |-> {}, met |-> TRUE, pg_heard |-> TRUE, pg_what |-> "join", pg_news |-> {}, pg_bad |-> {},
                gla_ord |-> sys.pg_order]
\* the first k updates, as one answer or (k = 1) as what it is
PgPlain(q, n, k, news, gla_item) ==
  LET seen == PgMerge(pgNet[q].seen, news.rows, PgUp(n))
      added == PgLess(seen, pgNet[q].seen)
      gone == PgLess(pgNet[q].seen, seen)
      m == pgNet[q].pg_meet[n]
  IN [PgOne(q, n) EXCEPT
        !.pg_seen = seen, !.pg_hollow = @ \ {e[2] : e \in seen}, !.pg_used = k,
        !.pg_list = IF m.pg_list # {} /\ PgTurned({e \in seen : e[1] \in PgUp(n)}, news.rows) THEN news.rows ELSE {},
        !.met = news.rows # {}, !.pg_heard = gla_item[1] \in {2, 3},
        !.pg_what = IF gone = {} THEN "join" ELSE "leave",
        !.pg_news = IF gone = {} THEN PgTold(added)
                    ELSE IF gla_item[3] # <<>> THEN {<<e[2], gla_item[3]>> : e \in gone} ELSE PgTold(gone),
        !.gla_ord = news.gla_ord]
\* Between the two messages of the meeting: what a join or a leave changes
\* of `prior`, all members of n before it. OTP 27 and 28 look the group of
\* a leave up in what they have of n, and the scope ends with badkey if
\* there is none. OTP 29 tells of the leave of a process that it has not
\* told of, and makes the group, with nobody in it, if there was none (or
\* takes it away again).
PgBetween(q, n, k, prior, gla_item) ==
  LET mine == PgMine(q, n)
      added == PgLess(gla_item[2], prior)
      gone == PgLess(prior, gla_item[2])
      seen == PgMerge(pgNet[q].seen, PgLess(mine, gone) \cup added, PgUp(n))
      gla_groups == {e[2] : e \in gone}
      gla_none == {g \in gla_groups : ~\E e \in pgNet[q].seen : e[2] = g}
      gla_empty == pgNet[q].pg_hollow \ {e[2] : e \in seen}
  IN [PgOne(q, n) EXCEPT
        !.pg_seen = seen, !.pg_used = k,
        !.pg_hollow = IF GlaOtp < 29 THEN {} ELSE (gla_empty \ gla_none) \cup (gla_none \ gla_empty),
        !.pg_held = IF PgLess(gla_item[2], seen) = {} THEN {} ELSE PgAnswer(gla_item[2]),
        !.pg_what = IF gone = {} THEN "join" ELSE "leave",
        !.pg_news = IF gone = {} THEN PgTold({e \in seen : PgKey(e) \in {PgKey(f) : f \in added}})
                    ELSE {x \in (IF gla_item[3] # <<>> THEN {<<g, gla_item[3]>> : g \in gla_groups} ELSE PgTold(gone)) :
                            GlaOtp >= 29 \/ x[1] \notin gla_none},
        !.pg_bad = IF GlaOtp >= 29 THEN {} ELSE {g \in gla_groups : ~\E e \in mine : e[2] = g}]
\* ... and the answer after them. OTP 27 and 28 replace the list of a group
\* of which they have members of n already, and tell nobody: a member that
\* was there before is never announced. OTP 29 tells of those that are new.
PgAfter(q, n) ==
  LET m == pgNet[q].pg_meet[n]
      mine == PgMine(q, n)
      old == pgNet[q].seen
      late == PgMerge(old, m.pg_held, PgUp(n))
      gla_groups == {e[2] : e \in m.pg_held}
      gla_new == {g \in gla_groups : ~\E e \in mine : e[2] = g}
      gla_now(g) == \/ PgWatched(q, g)
                    \/ /\ g \notin gla_new /\ PgLess({e \in m.pg_held : e[2] = g}, mine) = {}
                       /\ PgUnsure(old, {e \in mine : e[2] = g})
  IN IF GlaOtp >= 29
     THEN {[PgOne(q, n) EXCEPT !.pg_seen = late, !.pg_hollow = @ \ gla_groups, !.pg_news = PgTold(PgLess(late, old)),
                              !.pg_list = IF GlaPgWatched /\ PgTurned({e \in late : e[1] \in PgUp(n)}, m.pg_held) THEN m.pg_held ELSE {}]}
     ELSE {LET gla_sorted == PgReordered(m.pg_held, gla_ord)
               gla_kept == {g \in gla_groups \ gla_new :
                              LET gla_has == {e \in mine : e[2] = g}
                                  gla_gets == {e \in gla_sorted : e[2] = g}
                              IN PgLess(gla_gets, gla_has) = {} /\ PgStays(gla_has, gla_gets)}
               seen == PgFront(old, gla_sorted, gla_groups \ gla_kept)
           IN [PgOne(q, n) EXCEPT !.pg_seen = seen, !.pg_news = PgTold({e \in gla_sorted : e[2] \in gla_new}), !.gla_ord = gla_ord] :
             gla_ord \in PgAnswerOrders(PgChosen(m.pg_held, gla_now))}
\* the other scope, or the link to it, has ended
PgDown(q, n, k) ==
  LET m == pgNet[q].pg_meet[n]
      seen == PgMerge(pgNet[q].seen, {}, PgUp(n))
  IN [PgOne(q, n) EXCEPT !.pg_seen = seen, !.pg_used = k, !.met = FALSE, !.pg_heard = FALSE, !.pg_what = "leave",
                         !.pg_news = PgTold(IF m.pg_list # {} THEN m.pg_list ELSE PgMine(q, n))]
PgTakes(q, n) ==
  LET gla_queue == pgNet[q].pending[n]
      m == pgNet[q].pg_meet[n]
      gla_loose == {i \in 1..Len(gla_queue) : \A j \in 1..i : gla_queue[j][1] \in {0, 1}}
      gla_len == Cardinality(gla_loose)
      \* (what is taken together makes a difference to a watcher, and to
      \* what is certain when q's scope may still be asked back)
      gla_any == gla_len > 0 /\ (m.pg_asks \/ \E w \in sys.pgWatch : w.scope = q)
  IN IF m.pg_held # {}
     THEN PgAfter(q, n) \cup
          (IF gla_queue = <<>> THEN {}
           ELSE IF gla_queue[1][1] = 4 THEN {PgDown(q, n, 1)}
           ELSE IF gla_queue[1][1] \in {1, 2} THEN {PgBetween(q, n, 1, m.pg_held, gla_queue[1])}
           ELSE {})
     ELSE IF gla_queue = <<>> THEN {}
     ELSE IF gla_queue[1][1] = 4 THEN {PgDown(q, n, 1)}
     ELSE UNION {{PgPlain(q, n, k, news, gla_queue[k]) : news \in PgNews(q, gla_queue[k][2], k, gla_any)} :
                   k \in (IF gla_any THEN gla_loose ELSE {1})}
          \cup (IF gla_any /\ gla_len < Len(gla_queue) /\ gla_queue[gla_len + 1][1] = 4 THEN {PgDown(q, n, gla_len + 1)} ELSE {})
          \cup {PgBetween(q, n, i + 1, gla_queue[i][2], gla_queue[i + 1]) :
                  i \in {i \in gla_loose : i < Len(gla_queue) /\ gla_queue[i][2] # {} /\ gla_queue[i + 1][1] \in {1, 2}}}
\* pgNet after x, one of PgTakes(q, n)
PgTook(q, n, x) ==
  LET gla_rest == SubSeq(pgNet[q].pending[n], x.pg_used + 1, Len(pgNet[q].pending[n]))
      gla_ends == {i \in 1..Len(gla_rest) : gla_rest[i][1] = 4}
      \* (what is certain now of the updates of the same scope)
      gla_sure(i) == IF ~x.met \/ \E j \in gla_ends : j <= i THEN gla_rest[i]
                     ELSE [gla_rest[i] EXCEPT ![1] = IF x.pg_held # {} /\ @ \in {1, 2} THEN 2 ELSE 3]
      m == pgNet[q].pg_meet[n]
      gla_met == m.met \/ (x.met /\ gla_ends = {})
      gla_over == IF gla_met /\ x.pg_held = {} THEN PgMates(sys, q, n) ELSE {}
      \* (an order that is chosen here is that of all lists)
      gla_all == IF x.gla_ord = sys.pg_order \/ ~GlaPgLazy THEN pgNet
                 ELSE [r \in DOMAIN pgNet |-> [pgNet[r] EXCEPT !.seen = PgKeep(@, x.gla_ord)]]
  IN [r \in DOMAIN pgNet |->
        IF r = q THEN [seen |-> PgKeep(x.pg_seen, x.gla_ord), pg_hollow |-> x.pg_hollow,
                       pending |-> [pgNet[q].pending EXCEPT ![n] = [i \in 1..Len(gla_rest) |-> gla_sure(i)]],
                       pg_meet |-> [pgNet[q].pg_meet EXCEPT ![n] =
                                      [met |-> gla_met, pg_asks |-> m.pg_asks /\ ~x.pg_heard, pg_held |-> x.pg_held, pg_list |-> x.pg_list]]]
        ELSE IF r \in gla_over THEN [gla_all[r] EXCEPT !.pg_meet[sys.place[q]].pg_asks = FALSE]
        ELSE gla_all[r]]
PgDeliver(q) ==
  /\ halt = <<>>
  /\ \E n \in DOMAIN pgNet[q].pending : \E x \in PgTakes(q, n) :
       LET gla_news == {y \in x.pg_news : PgWatched(q, y[1])}
           gla_mixed == GlaPgWatched /\ x.pg_what = "leave" /\ gla_news # {} /\ PgLess(x.pg_seen, pgNet[q].seen) # {}
       IN \E line \in PgLines(gla_news, {}) :
            LET r == PgTell(SysOk(True, sys, mbox), q, x.pg_what, line)
                gla_ends == x.pg_bad # {} /\ r.over = <<>>
            IN /\ sys' = PgKnown(x.gla_ord)
               /\ halt' = IF gla_mixed THEN <<"unsupported", "pg monitor of a remote update with joins and leaves">>
                          ELSE IF r.over = <<>> THEN <<>> ELSE <<"overflow", "mailbox", r.over[1]>>
               /\ mbox' = IF gla_ends THEN [r.mb EXCEPT ![q] = <<>>] ELSE r.mb
               /\ status' = IF gla_ends
                            THEN [status EXCEPT ![q] =
                                    [alive |-> FALSE,
                                     reason |-> TTup(<<TTup(<<TAtom("badkey"), CHOOSE g \in x.pg_bad : TRUE>>), Nil>>)]]
                            ELSE status
               /\ frame' = IF gla_ends THEN [frame EXCEPT ![q] = DeadFrame] ELSE frame
               /\ pgNet' = IF gla_ends
                           THEN [pgNet EXCEPT ![q].pending = [y \in DOMAIN @ |-> <<>>],
                                              ![q].pg_meet = [y \in DOMAIN @ |-> PgStrangers]]
                           ELSE PgTook(q, n, x)
               /\ last' = [act |-> IF gla_ends THEN "pg_ends" ELSE "pg_sync", p |-> q, in |-> <<>>, out |-> <<>>, loc |-> ""]
  /\ GlaLifeAfter
  /\ gla_turn' = 0
  /\ UNCHANGED <<st, result, refc, heap, gla_doze, gla_far>>

\* A scope can be asked twice by the same one: when both hear of a new
\* link, or start at the same time, each asks by itself and once more when
\* it is asked by a scope that it does not know yet. The second answer can
\* come after joins that q's scope was told of as such. On OTP 27 and 28 it
\* has the order of the pids, and where the members it has of a group are
\* in another one, they are replaced by the answer, in front of all others
\* (sync_groups/5). No subscriber is told. It may never come: no step of
\* GlaFair. (When it can still come is not followed: after any join. In
\* the order of the pids the members stay as they are, so this ends.)
PgReplaced(old, rows, gla_ord) ==
  LET gla_sorted == PgReordered(rows, gla_ord)
      gla_of(S, g) == {e \in S : e[2] = g}
  IN PgFront(old, gla_sorted, {g \in {e[2] : e \in rows} : ~PgStays(gla_of(rows, g), gla_of(gla_sorted, g))})
PgSecond(q) ==
  /\ GlaOtp < 29 /\ halt = <<>> /\ ~GlaPgFlat
  /\ \E n \in {n \in DOMAIN pgNet[q].pending : pgNet[q].pg_meet[n].pg_held = {}} :
       LET rows == {e \in pgNet[q].seen : sys.place[e[1]] = n}
           gla_now(g) == PgWatched(q, g) \/ PgUnsure(pgNet[q].seen, {e \in rows : e[2] = g})
       IN /\ PgMany(rows) # {} /\ ~Ended
          /\ \E gla_ord \in PgAnswerOrders(PgChosen(rows, gla_now)) :
               LET after == PgReplaced(pgNet[q].seen, rows, gla_ord)
               IN /\ after # pgNet[q].seen
                  /\ pgNet' = [r \in DOMAIN pgNet |-> [pgNet[r] EXCEPT !.seen = PgKeep(IF r = q THEN after ELSE @, gla_ord)]]
                  /\ sys' = PgKnown(gla_ord)
  /\ last' = [act |-> "pg_again", p |-> q, in |-> <<>>, out |-> <<>>, loc |-> ""]
  /\ gla_turn' = 0
  /\ UNCHANGED <<status, st, frame, mbox, result, refc, heap, halt, lifecycle, gla_doze, gla_far>>

\* (what every local step writes after the kernel's step: pg's view
\* of the nodes, the starts and ends of processes)
GlaStepAfter ==
  \* With no old view and no new scope, PgOwners would give the
  \* same empty function even if a link changed.
  /\ pgNet' = IF GlaNodes = {} \/ (pgNet = <<>> /\ sys'.pgs = {})
                 \/ (sys.pg = sys'.pg /\ sys.pgs = sys'.pgs /\ sys.conn = sys'.conn /\ sys.pg_order = sys'.pg_order)
              THEN pgNet ELSE [q \in PgOwners(sys') |-> PgNext(sys', q)]
  /\ GlaLifeAfter

\* With no priority steps, go straight to the same actions as the
\* ELSE of KernelStep. Every lookup in the step walks TLC's context:
\* keep the priority choice and its bindings out of the ordinary search.
ViaStep(Op(_)) == Op(0)

Next ==
  LET full == {q \in DOMAIN pgNet : \E n \in DOMAIN pgNet[q].pending : Len(pgNet[q].pending[n]) > MaxMailbox}
  IN IF halt = <<>> /\ full # {}
     THEN LET q == CHOOSE q \in full : TRUE
          IN /\ Halt(<<"overflow", "mailbox", q>>,
                     [act |-> "pg_sync", p |-> q, in |-> <<>>, out |-> <<>>, loc |-> ""])
             /\ gla_turn' = 0
             /\ UNCHANGED <<pgNet, lifecycle, heap, sys, gla_doze, gla_far>>
     ELSE \/ /\ IF GlaNodeSteps THEN ViaStep(KernelStep)
                 ELSE ViaStep(GlaAllSteps) /\ GlaOrdinaryAfter
             /\ GlaStepAfter
          \/ (\E q \in DOMAIN pgNet : PgDeliver(q) \/ PgSecond(q))

(* Random search (step 114): Next written as a disjunction at the top, so  *)
(* that TLC's simulation takes it apart into actions (one for each process *)
(* of Procs, one for each kind of step of the system, the overflow), picks *)
(* one at random and works out the successors of that one only (another    *)
(* if it has none; a run ends as deadlocked only when none has one). It is *)
(* Next with the IF and GlaStepAfter distributed over GlaAllSteps' \/:     *)
(* the same steps, from every state; only the chances of a step differ.    *)
(* Steps of a node are always apart here (GlaNodeSteps is FALSE in a      *)
(* random search, and MC assumes it), and KernelStep is then GlaAllSteps  *)
(* with gla_turn and gla_doze as below. The list of steps is GlaAllSteps'  *)
(* own (test/step114_random_speed_test.exs compares the two).             *)
GlaSimFull == halt = <<>> /\ \E q \in DOMAIN pgNet : \E n \in DOMAIN pgNet[q].pending : Len(pgNet[q].pending[n]) > MaxMailbox
GlaSimAfter ==
  /\ gla_turn' = 0
  /\ gla_doze' = IF sys'.now = sys.now THEN gla_doze ELSE {}
  /\ gla_far' = GlaNoFar
  /\ GlaStepAfter
GlaSimNext(gla_any) ==
  \/ /\ GlaSimFull
     /\ LET full == {q \in DOMAIN pgNet : \E n \in DOMAIN pgNet[q].pending : Len(pgNet[q].pending[n]) > MaxMailbox}
            q == CHOOSE q \in full : TRUE
        IN /\ Halt(<<"overflow", "mailbox", q>>,
                   [act |-> "pg_sync", p |-> q, in |-> <<>>, out |-> <<>>, loc |-> ""])
           /\ gla_turn' = 0
           /\ UNCHANGED <<pgNet, lifecycle, heap, sys, gla_doze, gla_far>>
  \/ \E p \in Procs :
       /\ ~GlaSimFull
       /\ Via2(GlaProcessStep, p, NoPendingExits)
       /\ GlaSimAfter
  \/ ~GlaSimFull /\ (\E d \in sys.doomed : Reap(d) \/ ReapNamed(d) \/ ReapRpc(d) \/ ReapLink(d)) /\ GlaSimAfter
  \/ ~GlaSimFull /\ (\E m \in sys.mons : LateDown(m)) /\ GlaSimAfter
  \/ ~GlaSimFull /\ (\E t \in sys.timers : Fire(t) \/ Forget(t) \/ Land(t)) /\ GlaSimAfter
  \/ ~GlaSimFull /\ (\E e \in sys.pg : PgForget(e)) /\ GlaSimAfter
  \/ ~GlaSimFull /\ (\E e \in sys.glCalls : GlAdvance(e)) /\ GlaSimAfter
  \/ ~GlaSimFull /\ (\E e \in sys.gl : GlForget(e)) /\ GlaSimAfter
  \/ ~GlaSimFull /\ (\E e \in sys.rgp : RgForget(e)) /\ GlaSimAfter
  \/ ~GlaSimFull /\ ConnectPending /\ GlaSimAfter
  \/ ~GlaSimFull /\ (\E w \in sys.gnWrites : GnDeliver(w)) /\ GlaSimAfter
  \/ ~GlaSimFull /\ GnPartition /\ GlaSimAfter
  \/ ~GlaSimFull /\ GnReach /\ GlaSimAfter
  \/ ~GlaSimFull /\ GnExchange(TRUE) /\ GlaSimAfter
  \/ ~GlaSimFull /\ GnResolved /\ GlaSimAfter
  \/ ~GlaSimFull /\ (\E e \in sys.gn : GnDown(e)) /\ GlaSimAfter
  \/ ~GlaSimFull /\ Tick /\ GlaSimAfter
  \/ ~GlaSimFull /\ TimerStall /\ GlaSimAfter
  \/ ~GlaSimFull /\ CallStall /\ GlaSimAfter
  \/ ~GlaSimFull /\ Stutter /\ GlaSimAfter
  \/ ~GlaSimFull /\ (\E q \in DOMAIN pgNet : PgDeliver(q) \/ PgSecond(q))
(* The constraint of a random search: false in a state whose only step is  *)
(* the stutter (a finished run, a halt), so that TLC ends the run there    *)
(* instead of stuttering to the depth. TLC checks the invariants on a      *)
(* state before it looks at the constraint, and a state with no step at    *)
(* all (a deadlock) has no stutter either: there it is true.               *)
GlaSimGoOn == ~((Terminal /\ Settled) \/ halt # <<>>) \/ ENABLED (Next /\ vars' # vars)

(* For the runner: the budget is used up and a timer could still reach a   *)
(* live process (one cancelled asynchronously included). The behaviours in *)
(* which it fires are not explored, whatever happens to the timer later,   *)
(* so a pass is a pass within that budget. Said once per TLC worker.       *)
TimerCut == /\ halt = <<>>
            /\ \E t \in sys.timers : /\ Spent(t) /\ ~Held(t) /\ ~t.done /\ ~t.fly
                                      /\ LET q == ResAt(t.ref[1], t.to) IN q # NoProc /\ Alive(q)
GlaTimerProbe ==
  /\ TimerCut => (TLCGet(1) \/ (PrintT("GLA_TIMER_CUT") /\ TLCSet(1, TRUE)))
  /\ (halt = <<>> /\ CallOut) => (TLCGet(3) \/ (PrintT("GLA_CALL_CUT") /\ TLCSet(3, TRUE)))

-----------------------------------------------------------------------------
(* Generic properties *)

(* Violated when a bound was exceeded or unsupported code was reached.     *)
(* The runner reports that as inconclusive / unsupported, not as a bug.    *)
GlaNoHalt == halt = <<>>

(* normal, shutdown and {shutdown, Term} are how OTP processes stop on     *)
(* purpose; anything else is a crash.                                      *)
NormalExit(r) == \/ r = TAtom("normal") \/ r = TAtom("shutdown")
                 \/ IsTup(r, 2) /\ Elem(r, 1) = TAtom("shutdown")
(* A scenario may declare that a process ends with a given reason.        *)
Expected(p) == ~Alive(p) /\ <<p, status[p].reason>> \in ExpectExit
\* (ended with its node, which the scenario stopped: NodeDown)
Downed(p) == ~Alive(p) /\ "lc" \in DOMAIN status[p] /\ status[p].reason = TAtom("$nodedown")
\* The worker of an :erpc call ends with exit({Ref, return, Value}) or the
\* exception in that place (erpc:execute_call/4): how it hands over the
\* result, and no crash (no report is logged for it either). Whoever is
\* linked to it does end with that reason.
RpcExit(p) == /\ ~Alive(p) /\ p \in sys.rpcw
              /\ LET r == status[p].reason
                 IN (IsTup(r, 3) \/ IsTup(r, 4)) /\ IsRef(Elem(r, 1))
                    /\ Elem(r, 2) \in {TAtom("return"), TAtom("throw"), TAtom("exit"), TAtom("error")}
GnCancelled(p) == ~Alive(p) /\ "lc" \in DOMAIN status[p] /\ status[p].reason = TAtom("killed")
NoCrash == \A p \in Procs : Alive(p) \/ Unborn(p) \/ NormalExit(status[p].reason) \/ Expected(p) \/ Downed(p) \/ RpcExit(p) \/ GnCancelled(p)

(* The call that p waits in, for GlaPlus.Laws.answered/1 (step 198):       *)
(* {taken, Server} when the request is no longer on its way or in a        *)
(* mailbox, {answered, Server} when the reply is on its way or there,      *)
(* {given_up, nil} in the state in which its call has just timed out, else *)
(* nil. A server that ends in the step in which it takes the request had   *)
(* it: `last` says so (it is in the states of a liveness check).           *)
GlaTookAndDied(q, gla_ref) ==
  /\ last.act # "init" /\ last.p = q
  /\ \/ last.act = "recv" /\ last.in.k = "call" /\ last.in.ref = gla_ref
     \/ last.act = "event" /\ last.in.type = TTup(<<TAtom("call"), TTup(<<TPid(gla_ref[1]), TagTerm(gla_ref)>>)>>)
GlaCallOf(p) ==
  LET gla_w == frame[p].wait
      gla_mail(k) == \E d \in sys.doomed : d[4] = "mail" /\ d[2].k = k /\ d[2].ref = gla_w.ref
      gla_queued == \E q \in Procs : \E i \in 1..Len(mbox[q]) :
                      LET m == AsCall(mbox[q][i]) IN m.k = "call" /\ m.ref = gla_w.ref
      gla_is(gla_what) == TTup(<<TAtom(gla_what), TPid(gla_w.to)>>)
  IN IF ~Alive(p) THEN TAtom("nil")
     ELSE IF last.act \in {"down", "fartimeout"} /\ last.p = p /\ last.out[1] \in {"exit", "callexit"}
             /\ Elem(last.out[2], 1) = TAtom("timeout")
     THEN TTup(<<TAtom("given_up"), TAtom("nil")>>)
     ELSE IF ~Calling(p) THEN TAtom("nil")
     ELSE IF gla_w.to \notin Procs THEN TAtom("nil")
     ELSE IF ReplyIdx(p) > 0 \/ gla_mail("reply") \/ (\E d \in sys.doomed : d[4] = "mail" /\ d[1] = p /\ GlaHandReply(d[2], gla_w.ref)) THEN gla_is("answered")
     \* (a request that a cut took was never there, and its monitor is gone)
     ELSE IF gla_mail("call") \/ gla_queued \/ (FarWait(p) /\ ~\E m \in sys.mons : m.ref = gla_w.ref) THEN TAtom("nil")
     ELSE IF Alive(gla_w.to) \/ GlaTookAndDied(gla_w.to, gla_w.ref) THEN gla_is("taken")
     ELSE TAtom("nil")
\* A reply can have been sent by a third process, including by a plain
\* send. The carrier of a named send need not be its recipient.
GlaAnswerOnWay(p, ref) ==
  \E d \in sys.doomed :
    /\ d[4] = "mail"
    /\ (IF Len(d) = 7 THEN ResAt(d[3], d[6]) ELSE d[1]) = p
    /\ (IsReplyFor(d[2], ref) \/ GlaHandReply(d[2], ref))
\* A local synchronous call waits for its destination even after that
\* server returns noreply. It can call back into the caller from a later
\* callback. A reply already sent breaks the edge. For a tag passed to
\* somebody else, GlaStuck and the follow-up search decide below.
WaitsOn(p) ==
  IF /\ Alive(p) /\ Calling(p) /\ ReplyIdx(p) = 0
     \* (a call whose timeout the budget still allows gets out by itself)
     /\ ~(frame[p].wait.tmo /\ sys.ctmo < MaxCallTimeouts)
     \* (a call to another node gets out when the link goes)
     /\ ~FarWait(p)
     /\ Alive(frame[p].wait.to)
     /\ ~GlaAnswerOnWay(p, frame[p].wait.ref)
  THEN {frame[p].wait.to} ELSE {}
RECURSIVE WaitReach(_, _)
WaitReach(S, n) == IF n = 0 THEN S
                   ELSE WaitReach(S \cup UNION {WaitsOn(q) : q \in S}, n - 1)
\* A reply is the message {Tag, Reply}, whoever sends it (step 214). So a
\* cycle of calls is no deadlock while somebody outside it can still answer
\* one of them: who can go on and has the tag of the call, or can get it
\* (step 217). gla_x below is the tag, or the pid of a process. Where can it
\* be? In a term,
RECURSIVE GlaTermIn(_, _)
GlaTermIn(gla_v, gla_x) ==
  \/ gla_v = gla_x
  \/ IsTuple(gla_v) /\ \E i \in 1..Len(gla_v.t) : GlaTermIn(gla_v.t[i], gla_x)
  \/ IsList(gla_v) /\ \E i \in 1..Len(gla_v.l) : GlaTermIn(gla_v.l[i], gla_x)
  \/ IsImp(gla_v) /\ (GlaTermIn(gla_v.it, gla_x) \/ \E i \in 1..Len(gla_v.il) : GlaTermIn(gla_v.il[i], gla_x))
  \/ IsMap(gla_v) /\ \E k \in DOMAIN gla_v.m : GlaTermIn(k, gla_x) \/ GlaTermIn(gla_v.m[k], gla_x)
  \/ IsFun(gla_v) /\ \E i \in 1..Len(gla_v.f[3]) : GlaTermIn(gla_v.f[3][i], gla_x)
\* (the tag without the [alias | Tag] of a call with a timeout around it)
GlaTagOf(ref) == IF Len(ref) = 1 THEN ref[1] ELSE TRef(ref[1], ref[2])
\* in the fields of a message or of the context of a callback,
GlaAskedIn(gla_m, gla_x) ==
  \/ "ref" \in DOMAIN gla_m /\ GlaTagOf(gla_m.ref) = gla_x
  \/ "from" \in DOMAIN gla_m /\ (IF gla_m.k = "oddcall" THEN GlaTermIn(gla_m.from, gla_x) ELSE TPid(gla_m.from) = gla_x)
GlaInMsg(gla_m, gla_x) ==
  \/ GlaAskedIn(gla_m, gla_x)
  \/ \E gla_f \in DOMAIN gla_m \cap {"msg", "req", "val", "reason", "type", "content"} : GlaTermIn(gla_m[gla_f], gla_x)
GlaInEvent(gla_ev, gla_x) == GlaTermIn(gla_ev.type, gla_x) \/ GlaTermIn(gla_ev.content, gla_x)
\* in the variables of a function (a frame of the kernel's own with more than
\* terms in it is one that goes on at once: it counts as having gla_x),
GlaInEnv(gla_env, gla_x) ==
  \/ DOMAIN gla_env \cap {"o", "rest", "rep", "old"} # {}
  \/ \E gla_f \in DOMAIN gla_env :
       IF gla_f = "gla_raise" THEN GlaTermIn(RawReason(gla_env[gla_f][2]), gla_x) ELSE GlaTermIn(gla_env[gla_f], gla_x)
\* in what a process has: the function it is in and those that wait for it,
\* its state, dictionary, tables, mailbox and events,
GlaHas(p, gla_x) ==
  LET f == frame[p]
      gla_stk == StackOf(f.ctx)
  IN \/ GlaInEnv(f.env, gla_x)
     \/ \E i \in 1..Len(gla_stk) : GlaInEnv(gla_stk[i].env, gla_x)
     \/ f.ctx.k \in {"call", "oddcall"} /\ GlaAskedIn(f.ctx, gla_x)
     \/ "ev" \in DOMAIN f.ctx /\ GlaInEvent(f.ctx.ev, gla_x)
     \/ "mfa" \in DOMAIN f.wait /\ GlaTermIn(f.wait.mfa, gla_x)
     \/ "args" \in DOMAIN f.wait /\ \E i \in 1..Len(f.wait.args) : GlaTermIn(f.wait.args[i], gla_x)
     \* (the reason of the process it called or started, dead and maybe
     \* buried: CallerDown and StartDone read it there. Between two nodes
     \* the reason is in the DOWN message: GlaComes)
     \/ /\ (Calling(p) /\ ~FarWait(p)) \/ Starting(p)
        /\ f.wait.to \in Procs /\ ~Alive(f.wait.to)
        /\ GlaTermIn(status[f.wait.to].reason, gla_x)
     \/ st[p] # NoneT /\ GlaTermIn(st[p], gla_x)
     \/ \E gla_k \in DOMAIN heap[p].pd : GlaTermIn(gla_k, gla_x) \/ GlaTermIn(heap[p].pd[gla_k], gla_x)
     \/ \E gla_t \in DOMAIN heap[p].tabs : \E i \in 1..Len(heap[p].tabs[gla_t].objs) : GlaTermIn(heap[p].tabs[gla_t].objs[i], gla_x)
     \/ \E i \in 1..Len(mbox[p]) : GlaInMsg(mbox[p][i], gla_x)
     \/ \E i \in 1..Len(sys.sm[p].q) : GlaInEvent(sys.sm[p].q[i], gla_x)
     \/ \E i \in 1..Len(sys.sm[p].post) : GlaInEvent(sys.sm[p].post[i], gla_x)
\* where every process can read it,
GlaPublic(gla_x) ==
  \/ \E gla_e \in sys.pt : GlaTermIn(gla_e[1][2], gla_x) \/ GlaTermIn(gla_e[2], gla_x)
  \/ \E gla_e \in sys.rg \cup sys.rgm : GlaTermIn(gla_e.key, gla_x) \/ GlaTermIn(gla_e.val, gla_x)
  \/ GlaSharedEts /\ \E q \in Procs : \E gla_t \in DOMAIN heap[q].tabs :
       /\ heap[q].tabs[gla_t].prot # "private"
       /\ \E i \in 1..Len(heap[q].tabs[gla_t].objs) : GlaTermIn(heap[q].tabs[gla_t].objs[i], gla_x)
\* Before an exit has been processed, its reason can still reach a linked
\* process or a monitor. An heir may receive both the table and a gift.
GlaOnExit(q, gla_to, gla_x) ==
  \/ ~Alive(q) /\ GlaTermIn(status[q].reason, gla_x) /\ Unburied(q)
  \/ \E gla_t \in DOMAIN heap[q].tabs :
       LET tab == heap[q].tabs[gla_t]
       IN /\ tab.heir # <<>> /\ tab.heir[1] \in gla_to
          /\ \/ Len(tab.heir) = 2 /\ GlaTermIn(tab.heir[2], gla_x)
             \/ \E i \in 1..Len(tab.objs) : GlaTermIn(tab.objs[i], gla_x)
\* or on its way to one of gla_to, also as what a timer will send.
GlaComes(gla_to, gla_x) ==
  \/ \E q \in Procs : GlaOnExit(q, gla_to, gla_x)
  \/ \E e \in sys.mtag : e[1][1] \in gla_to /\ GlaTermIn(e[2], gla_x)
  \/ \E d \in sys.doomed :
       IF d[4] = "erpc" THEN GlaTermIn(d[2].job, gla_x)
       \* (a name can have another process when the message arrives)
       ELSE /\ d[4] \in {"mail", "down", "cutdown", "exit", "link", "farexit"} /\ (d[1] \in gla_to \/ Len(d) = 7)
            /\ IF "k" \in DOMAIN d[2] THEN GlaInMsg(d[2], gla_x) ELSE GlaTermIn(d[2], gla_x)
  \/ \E t \in sys.timers :
       /\ ~t.done /\ ~t.gone
       \* A gen_statem receives the name of its timeout as part of the event type.
       /\ (t.msg # NoneT /\ GlaTermIn(t.msg, gla_x)) \/ (t.ev # NoneT /\ GlaTermIn(t.ev, gla_x))
       \* Named timers resolve the recipient when they fire.
       /\ (IsAtom(t.to) \/ ResAt(t.ref[1], t.to) \in gla_to)
\* gla_x is, or can get, where one of gla_free has it
GlaReaches(gla_free, gla_x) ==
  \/ \E q \in gla_free : GlaHas(q, gla_x)
  \/ gla_free # {} /\ GlaPublic(gla_x)
  \/ GlaComes(gla_free, gla_x)
\* The callers that nobody can answer: of all callers, the most that are left
\* when no call goes to a process outside, and nobody outside can get a tag.
RECURSIVE GlaStuck(_)
GlaStuck(gla_stuck) ==
  LET gla_free == {q \in Procs \ gla_stuck : Alive(q) /\ frame[q].pc \notin {"done", "exited"}}
      gla_left == {p \in gla_stuck :
                     /\ WaitsOn(p) # {} /\ WaitsOn(p) \subseteq gla_stuck
                     /\ ~GlaReaches(gla_free, GlaTagOf(frame[p].wait.ref))
                     /\ ~GlaComes({p}, GlaTagOf(frame[p].wait.ref))}
  IN IF gla_left = gla_stuck THEN gla_stuck ELSE GlaStuck(gla_left)
GlaInCycle(p) == Alive(p) /\ Calling(p) /\ p \in WaitReach(WaitsOn(p), Cardinality(Procs))
GlaCycleOf(p) == {q \in WaitReach(WaitsOn(p), Cardinality(Procs)) : p \in WaitReach(WaitsOn(q), Cardinality(Procs))}
\* The tags are looked for only where there is a cycle. One with a tag outside
\* it is an open question here: that process can answer, or keep the tag for
\* ever. The runner asks it when the search is over (wait_cycle/3 in check.ex).
NoWaitCycle ==
  LET gla_in == {p \in Procs : GlaInCycle(p)}
  IN \/ gla_in = {}
     \/ /\ gla_in \cap GlaStuck({q \in Procs : Alive(q) /\ Calling(q)}) = {}
        /\ TLCGet(8) \/ (PrintT("GLA_WAIT_OPEN") /\ TLCSet(8, TRUE))
\* What a step does to the call of p, which is in a cycle: a call of the cycle
\* has its answer, or nothing has changed. (Where a budget keeps a timer or a
\* timeout from firing nobody knows, and the check says that itself.)
GlaWaitStep(p) ==
  IF \/ TimerCut' \/ CallOut'
     \/ \E q \in GlaCycleOf(p) :
          /\ Alive(q)' /\ Calling(q)' /\ frame'[q].wait.ref = frame[q].wait.ref
          /\ ReplyIdx(q)' > 0 \/ GlaAnswerOnWay(q, frame[q].wait.ref)'
  THEN "answer"
  ELSE IF GlaInCycle(p)' /\ frame'[p].wait.ref = frame[p].wait.ref THEN "same" ELSE "other"

(* For the vacuity probe: this must be reachable, i.e. the invariant       *)
(* GlaNotSuccess must be VIOLATED in a separate run.                       *)
SuccessTerminal ==
  /\ halt = <<>>
  /\ Ended
  /\ \A p \in Procs : Alive(p) \/ Unborn(p) \/ NormalExit(status[p].reason) \/ Expected(p) \/ Downed(p) \/ RpcExit(p)
  \* (a process of a node that stopped, or of one that did not start again)
  /\ \A p \in Clients : frame[p].pc = "done" \/ Expected(p) \/ Downed(p) \/ (p \in GlaBootSet /\ Unborn(p))
GlaNotSuccess == ~SuccessTerminal
(* The same in the run that checks the properties: the first successful    *)
(* terminal state says so, and a pass needs no second run to know that     *)
(* there is one.                                                           *)
GlaSuccessProbe ==
  SuccessTerminal => (TLCGet(4) \/ (PrintT("GLA_SUCCESS_REACHED") /\ TLCSet(4, TRUE)))

-----------------------------------------------------------------------------
(* Fairness (step 192): what is certain to happen in the runs that an      *)
(* `eventually:` predicate is asked of. Only a liveness check reads this:  *)
(* the config has INIT and NEXT, and the property is GlaFair(0) => P. Next *)
(* and every property of states stay as they are.                          *)
(*                                                                         *)
(* All of it is weak fairness, WF_vars(A) for each action A below: a step  *)
(* that is possible from some moment on without a break is taken. One for  *)
(*   - each process: it goes on (GlaFairRun);                              *)
(*   - each sender and receiver: what is on its way between them arrives   *)
(*     (one condition for all pairs would be met by the messages of a pair *)
(*     that talks for ever, and the message of another could wait);        *)
(*   - each kind of step of the system. A run has finitely many deaths,    *)
(*     timers and late DOWN messages, so a condition for all of them       *)
(*     together is one for each. Requests to :global are told apart by the *)
(*     process that waits for them, updates of :pg by their scope.         *)
(* Not certain, on purpose: a cut (GlaCutNext), a node that stops or       *)
(* starts (NodeDown, NodeUp), the timeout of a call or of a start          *)
(* (CallTimeout, StartTimeout), the arrival of what is on its way between  *)
(* two nodes without a connection (GlaUnsure), and TimerStall and          *)
(* CallStall, which are no steps of the program. Which way a choice goes   *)
(* is not said either: a process goes on, with any of its successors. An   *)
(* exit signal is a step of the process whose code sends it, like its      *)
(* others: nothing tells a kill from outside from it.                      *)
(*                                                                         *)
(* It is not written with WF. TLC works out ENABLED without keeping the    *)
(* value of a LET, and the generated code is LETs in LETs: a step with     *)
(* some twenty lines of pure code took it for ever. So "can take a step"   *)
(* is a predicate of the state (GlaCanRun), and fairness is the same thing *)
(* said of whole runs:                                                     *)
(*   - a run with a last change is fair if nothing that is certain to      *)
(*     happen can happen after it;                                         *)
(*   - a run that changes for ever is fair if for each action A infinitely *)
(*     many of its steps are A, or are taken from a state in which A       *)
(*     cannot be (and that is WF: a state that is left for ever by no      *)
(*     step is not in such a run).                                         *)
(* TLC looks for a cycle once for each of the two.                         *)
(*                                                                         *)
(* `last` has to be in the states (no VIEW). TLC keeps one step from a     *)
(* state to a state: where two processes come from one state to the same   *)
(* view, it has the step of one of them, the other seems never to go on,   *)
(* no run is fair and every property holds (the two turners of             *)
(* test/step192_eventually_test.exs).                                      *)
GlaFairVars == <<status, st, frame, mbox, result, refc, heap, sys, halt, last>>
GlaFairRun(p) ==
  /\ halt = <<>> /\ Alive(p) /\ Calm
  /\ \/ Run(p)
     \/ GlaBehaviours /\ Receive(p)
     \/ frame[p].wait.w /\ (Resume(p) \/ GnResume(p) \/ CallerDown(p) \/ Recv(p))
     \/ GlaBehaviours /\ (SmStep(p) \/ SmFlush(p) \/ SmEnter(p))
     \/ GlaBehaviours /\ (Cont(p) \/ Terminate(p))
     \/ StartDone(p)
     \/ GlaBehaviours /\ (ParentExit(p) \/ StopAsked(p) \/ SysAsked(p))
     \/ AliasDrop(p)
GlaUnsure(d) == Wire(d) /\ ~GnUp(NodeAt(d[3]), NodeAt(d[1]))
GlaFairSignal(p, q) ==
  \E d \in Between(p, q) : ~GlaUnsure(d) /\ (Reap(d) \/ ReapNamed(d) \/ ReapRpc(d) \/ ReapLink(d))
GlaFairBury(gla_any) == \E p \in Procs : Bury(p)
GlaFairLate(gla_any) == \E m \in sys.mons : LateDown(m)
GlaFairTimer(gla_any) == \E t \in sys.timers : Fire(t) \/ Forget(t) \/ Land(t)
GlaFairTick(gla_any) == Tick
GlaFairPgForget(gla_any) == \E e \in sys.pg : PgForget(e)
GlaFairRgForget(gla_any) == \E e \in sys.rgp : RgForget(e)
GlaFairLock(p) == \E e \in sys.glCalls : e.by = p /\ GlAdvance(e)
GlaFairUnlock(gla_any) == \E e \in sys.gl : GlForget(e)
GlaFairName(p) == \E w \in sys.gnWrites : w.by = p /\ GnDeliver(w)
GlaFairConnect(gla_any) == ConnectPending
GlaFairPartition(gla_any) == GnPartition
GlaFairReach(gla_any) == GnReach
GlaFairExchange(gla_any) == GnExchange(FALSE)
GlaFairResolved(gla_any) == GnResolved
GlaFairNameDown(gla_any) == \E e \in sys.gn : GnDown(e)
GlaFairPg(q) == q \in DOMAIN pgNet /\ PgDeliver(q)

\* No query of another process holds p back, with one of these outcomes of
\* its code (GlaInLine: it waits for a signal that p sent, or an exit).
GlaFree(p, gla_outs, ctx) ==
  \/ sys.doomed = {}
  \/ \A gla_o \in gla_outs : \E gla_s \in {Settle(p, gla_o, StackOf(ctx))} :
       Len(gla_s.stk) > MaxStack \/ GlaInLine(p, gla_s.o)
\* A step that can lead back to where the process was: code that goes on, a
\* handle_continue/2 that asks for the same one again, an event of a
\* gen_statem that makes itself. (All others take a message, or end a
\* wait.) If p did the last step this one is worked out: the code first,
\* where TLC keeps the values, and ENABLED for the kernel's part of it.
GlaGoes(p, gla_o, mb, ctx, act, msg) ==
  \/ (last.act = "init" \/ last.p # p) /\ GlaFree(p, {gla_o}, ctx)
  \/ \E gla_s \in {Settle(p, gla_o, StackOf(ctx))} :
       ENABLED <<ApplySettled(p, gla_s, mb, ctx, [act |-> act, p |-> p, in |-> msg, out |-> <<>>, loc |-> ""])>>_GlaFairVars
\* What the code of p gives in its next step, where that is known without
\* the kernel's part: not of a gen_statem, of terminate/2, or behind a call
\* that failed or the start of a process.
GlaNextOut(p) ==
  LET f == frame[p]
      m == AsCall(Head(mbox[p]))
  IN IF f.wait.w
     THEN IF Calling(p) /\ ReplyIdx(p) > 0 THEN {Via5(Step, p, f.pc, f.env, GlaReplyVal(mbox[p][ReplyIdx(p)]), HeapOf(p))}
          ELSE IF Receiving(p) /\ RecvIdx(p) > 0
          THEN {Via5(Step, p, f.pc, f.env, TTup(<<TAtom("$msg"), AsTerm(mbox[p][RecvIdx(p)])>>), HeapOf(p))}
          ELSE {}
     ELSE CASE f.pc = "idle" ->
                 IF ~IsServer(p) \/ mbox[p] = <<>> \/ m.k \notin {"call", "oddcall", "cast", "info", "reply"} THEN {}
                 ELSE {CASE m.k = "call" -> Via5(HandleCall, p, m.req, TTup(<<TPid(m.from), TagTerm(m.ref)>>), st[p], HeapOf(p))
                         [] m.k = "oddcall" -> Via5(HandleCall, p, m.req, m.from, st[p], HeapOf(p))
                         [] m.k = "cast" -> Via4(HandleCast, p, m.req, st[p], HeapOf(p))
                         [] m.k = "reply" -> Via4(HandleInfo, p, TTup(<<TagTerm(m.ref), m.val>>), st[p], HeapOf(p))
                         [] OTHER -> Via4(HandleInfo, p, m.msg, st[p], HeapOf(p))}
            [] f.pc = "cont" -> {Via4(HandleContinue, p, f.env.arg, st[p], HeapOf(p))}
            [] f.pc = "timeout_zero" -> {Via4(HandleInfo, p, f.env.arg, st[p], HeapOf(p))}
            [] f.pc \in {"done", "exited", "smflush", "smenter", "term"} -> {}
            [] OTHER -> {Via5(Step, p, f.pc, f.env,
                              IF "timedout" \in DOMAIN f.wait THEN TAtom("$timeout") ELSE TAtom("ok"), HeapOf(p))}
\* The next step of p cuts a link (Node.disconnect/1). It can happen or
\* not, as every fault. (GlaCuts: some code has that call.)
GlaCutNext(p) ==
  /\ GlaCuts
  /\ \E gla_o \in GlaNextOut(p) :
       \E o \in {Settle(p, gla_o, IF frame[p].pc \in {"idle", "cont", "timeout_zero"} THEN <<>> ELSE StackOf(frame[p].ctx)).o} :
         /\ o.tag = "sys" /\ o.op = "disconnect" /\ IsAtom(o.args[1])
         /\ o.args[1] \in GlaNodes \ {NodeAt(p)} /\ Linked(sys, NodeAt(p), o.args[1])
\* ENABLED <<GlaFairRun(p)>>_GlaFairVars, but for a cut: the guards of its
\* actions. test/step198_can_run_test.exs compares the two.
GlaCanRun(p) ==
  /\ halt = <<>> /\ Alive(p) /\ Calm /\ ~GlaCutNext(p)
  /\ LET f == frame[p]
         i == sys.sm[p].q # <<>>
         m == Head(mbox[p])
         gla_ev == IF i THEN Head(sys.sm[p].q) ELSE SmEvent(AsCall(m))
         gla_asked == mbox[p] # <<>> /\ (FromParent(p, m) \/ StopReq(m) \/ SysReq(m))
     IN \/ IF f.wait.w
           THEN \/ Calling(p) /\ ((MailboxReady(p) /\ ReplyIdx(p) > 0 /\ GlaFree(p, GlaNextOut(p), f.ctx)) \/ (CallGone(p) /\ ReplyIdx(p) = 0))
                \/ GnRunnable(p)
                \/ /\ Receiving(p) /\ MailboxReady(p)
                   /\ \/ RecvIdx(p) > 0 /\ GlaFree(p, GlaNextOut(p), f.ctx)
                      \/ RecvIdx(p) = 0 /\ f.wait.after # TAtom("infinity") /\ (GlaClock => f.wait.at <= sys.now)
                \/ /\ Starting(p) /\ (StartIdx(p) > 0 \/ ~Alive(f.wait.to)) /\ GlaStartHeard(p)
                   /\ GlaAsyncSignals => ~\E d \in Between(f.wait.to, p) : d[4] \in {"linkreq", "unlinkreq"}
                   /\ LET gla_val == IF StartIdx(p) > 0 THEN mbox[p][StartIdx(p)].val
                                     ELSE TTup(<<TAtom("error"), status[f.wait.to].reason>>)
                      IN GlaFree(p, {Via5(Step, p, f.pc, [x \in DOMAIN f.env \cup {"gla_choice"} |->
                                                            IF x = "gla_choice" THEN gla_val ELSE f.env[x]],
                                          TAtom("ok"), HeapOf(p))}, f.ctx)
           ELSE CASE f.pc \in {"done", "exited"} -> FALSE
                  [] f.pc = "idle" ->
                       \/ /\ IsServer(p) /\ mbox[p] # <<>>
                          /\ \/ gla_asked
                             \/ MailboxReady(p) /\ GlaFree(p, GlaNextOut(p), f.ctx)
                       \/ /\ IsStatem(p) /\ ~i /\ gla_asked
                       \/ /\ IsStatem(p) /\ (i \/ mbox[p] # <<>>) /\ (i \/ ~gla_asked) /\ MailboxReady(p)
                          /\ GlaGoes(p, Via6(HandleEvent, p, gla_ev.type, gla_ev.content, Elem(st[p], 1), Elem(st[p], 2), HeapOf(p)),
                                     [mbox EXCEPT ![p] = AliasSeen(IF i THEN @ ELSE Tail(@))],
                                     [k |-> "statem", ev |-> gla_ev, internal |-> i], "event", gla_ev)
                  [] f.pc = "smenter" ->
                       LET gla_in == [type |-> TAtom("enter"), content |-> f.env.old]
                       IN GlaGoes(p, Via6(HandleEvent, p, gla_in.type, gla_in.content, Elem(st[p], 1), Elem(st[p], 2), HeapOf(p)), mbox,
                                  GlaEnterCtx(gla_in, f.env),
                                  "event", gla_in)
                  [] f.pc = "cont" -> GlaGoes(p, Via4(HandleContinue, p, f.env.arg, st[p], HeapOf(p)), mbox, [k |-> "cont"], "run", <<>>)
                  [] f.pc = "timeout_zero" -> GlaGoes(p, Via4(HandleInfo, p, f.env.arg, st[p], HeapOf(p)), mbox, [k |-> "info"], "run", <<>>)
                  [] f.pc = "smflush" -> TRUE
                  [] f.pc = "term" ->
                       GlaFree(p, {Via4(HandleTerminate, p, IF "arg" \in DOMAIN f.env THEN f.env.arg ELSE f.env.reason,
                                        st[p], HeapOf(p))}, f.ctx)
                  [] OTHER -> GlaGoes(p, Via5(Step, p, f.pc, f.env,
                                              IF "timedout" \in DOMAIN f.wait THEN TAtom("$timeout") ELSE TAtom("ok"), HeapOf(p)),
                                      mbox, f.ctx, "run", <<>>)
        \/ \E gla_i \in 1..Len(mbox[p]) : Unseen(mbox[p][gla_i])
\* ENABLED <<Op(x)>>_vars for an action of the system
GlaCanDo(Op(_), x) == ENABLED <<Op(x)>>_GlaFairVars
GlaCanPg(q) == halt = <<>> /\ q \in DOMAIN pgNet /\ ~PgIdle(q)
\* the step taken is Op(x), or Op(x) could not be taken
GlaTookOrNot(Op(_), x) == Op(x) \/ ~GlaCanDo(Op, x)
\* ... p's, which the trace says is p's
GlaRanOrNot(p) == (last'.p = p /\ GlaFairRun(p)) \/ ~GlaCanRun(p)
GlaGotOrNot(p, q) == GlaFairSignal(p, q) \/ ~ENABLED <<GlaFairSignal(p, q)>>_GlaFairVars
GlaHeardOrNot(q) == GlaFairPg(q) \/ ~GlaCanPg(q)
\* nothing that is certain to happen can happen
GlaRests(gla_any) ==
  /\ \A p \in Procs : ~GlaCanRun(p)
  /\ \A p, q \in Procs : ~ENABLED <<GlaFairSignal(p, q)>>_GlaFairVars
  /\ ~GlaCanDo(GlaFairBury, 0) /\ ~GlaCanDo(GlaFairLate, 0) /\ ~GlaCanDo(GlaFairTimer, 0)
  /\ ~GlaCanDo(GlaFairTick, 0) /\ ~GlaCanDo(GlaFairPgForget, 0) /\ ~GlaCanDo(GlaFairRgForget, 0)
  /\ \A p \in Procs : ~GlaCanDo(GlaFairLock, p) /\ ~GlaCanDo(GlaFairName, p) /\ ~GlaCanPg(p)
  /\ ~GlaCanDo(GlaFairUnlock, 0) /\ ~GlaCanDo(GlaFairConnect, 0) /\ ~GlaCanDo(GlaFairPartition, 0)
  /\ ~GlaCanDo(GlaFairReach, 0) /\ ~GlaCanDo(GlaFairExchange, 0) /\ ~GlaCanDo(GlaFairResolved, 0)
  /\ ~GlaCanDo(GlaFairNameDown, 0)
GlaFair(gla_any) ==
  \/ <>[]GlaRests(0)
  \/ /\ \A p \in Procs : []<><<GlaRanOrNot(p)>>_vars
     /\ \A p \in Procs : \A q \in Procs : []<><<GlaGotOrNot(p, q)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairBury, 0)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairLate, 0)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairTimer, 0)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairTick, 0)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairPgForget, 0)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairRgForget, 0)>>_vars
     /\ \A p \in Procs : []<><<GlaTookOrNot(GlaFairLock, p)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairUnlock, 0)>>_vars
     /\ \A p \in Procs : []<><<GlaTookOrNot(GlaFairName, p)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairConnect, 0)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairPartition, 0)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairReach, 0)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairExchange, 0)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairResolved, 0)>>_vars
     /\ []<><<GlaTookOrNot(GlaFairNameDown, 0)>>_vars
     /\ \A q \in Procs : []<><<GlaHeardOrNot(q)>>_vars
(* A run in which a timer or a call with a timeout waits for ever because  *)
(* the budget is used up is cut off there, as a halted one is: the program *)
(* would go on (GlaTimerProbe says that such states were reached).         *)
GlaCutOff == halt = <<>> /\ (BudgetOut \/ CallOut)

-----------------------------------------------------------------------------
(* Observations for user properties. Properties may use these and nothing  *)
(* else: the folding of steps is only valid for these observations.        *)
Done(p)     == frame[p].pc = "done"
Result(p)   == result[p]
State(p)    == st[p]
=============================================================================
