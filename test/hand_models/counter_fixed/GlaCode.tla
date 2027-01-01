------------------------------ MODULE GlaCode ------------------------------
(* HAND-WRITTEN reference model of test/fixtures/counter_fixed.ex (step 0).      *)
(* It has the shape the compiler is expected to generate.                  *)
EXTENDS GlaTerm

CONSTANTS srv, ca, cb

Procs   == {srv, ca, cb}
Servers == {srv}
Clients == {ca, cb}

Resolve(t) == IF IsPid(t) /\ PidOf(t) \in Procs THEN PidOf(t) ELSE "noproc"
StaticName(q) == Nil
\* (what the kernel takes from the generated library for registries and
\* pg, which a hand-written model has no use for)
ViaReg(t) == FALSE
ViaBad(t, rgk, alive) == FALSE
ViaIn(t, rg, alive) == "noproc"
PidRank(p) == 0
SortTermSet(S) == <<>>
PidSeq(S) == <<>>

\* Counter.init/1                                   counter_fixed.ex:4
S1(self, e, r, h) == ORet(TTup(<<TAtom("ok"), e.n>>), h, "counter_fixed.ex:4")

\* CounterFixed.handle_call/3                       counter_fixed.ex:5
EHandleCall(self, req, from, n, h) ==
  IF req = TAtom("inc")
  THEN LET s == BifAdd(n, TInt(1))
       IN  IF s.ok
           THEN ORet(TTup(<<TAtom("reply"), TAtom("ok"), s.v>>), h, "counter_fixed.ex:5")
           ELSE OExit(s.v, "counter_fixed.ex:5")
  ELSE OExit(TAtom("function_clause"), "counter_fixed.ex:5")

\* CounterFixedClient.increment/1                   counter_fixed.ex:11
S2(self, e, r, h) == OCall(e.pid, TAtom("inc"), "S4", <<>>, h, "counter_fixed.ex:11")
S3(self, e, r, h) == OUnsup(0, "")
S4(self, e, r, h) == ORet(r, h, "counter_fixed.ex:11")

Step(self, pc, e, r, h) ==
  CASE pc = "S1" -> S1(self, e, r, h)
    [] pc = "S2" -> S2(self, e, r, h)
    [] pc = "S3" -> S3(self, e, r, h)
    [] pc = "S4" -> S4(self, e, r, h)

InitFrame(p) ==
  IF p = srv
  THEN [pc |-> "S1", env |-> [n |-> TInt(0)], wait |-> [w |-> FALSE], ctx |-> [k |-> "init"]]
  ELSE [pc |-> "S2", env |-> [pid |-> TPid(srv)], wait |-> [w |-> FALSE], ctx |-> [k |-> "script"]]

HandleCall(p, req, from, s, h) == EHandleCall(p, req, from, s, h)
HandleCast(p, req, s, h)    == OExit(TAtom("function_clause"), "counter_fixed.ex")
HandleInfo(p, msg, s, h)    == ORet(TTup(<<TAtom("noreply"), s>>), h, "counter_fixed.ex")
RecvMatch(self, pc, e, m, h) == FALSE   \* no receive in this model
Statems == {}
Spares == <<>>
StartMods == {}
StartSmMods == {}
EnterStatems == {}
EnterSmMods == {}
TermMods == {}
KeepAlive == {}
ExpectExit == {}
CatchSegs == {}
GlaSleepSegs == {}
GlaNodeSteps == FALSE
GlaFarSteps == FALSE
GlaHalts == FALSE
GlaGlobal == FALSE
GlaPgWatched == FALSE
GlaPgOrdered == FALSE
GlaPgEager == FALSE
GlaPgByStart == FALSE
GlaCuts == FALSE
GlaClock == FALSE
GlaClockQuiet == FALSE
GlaSharedEts == FALSE
GlaOtp == 28
GlaAsyncSignals == FALSE
GlaLifecycle == FALSE
GlaNodes == {}
GlaInitialNode(p) == TAtom("nonode@nohost")
GlaInitialLinks == {}
GlaConnectAll == FALSE
GlaAutoConnect == TRUE
GlaBoots == [gla_n \in GlaNodes |-> <<>>]
GlaBootSet == {}
GlaRegistrySource == FALSE
InsertOne(tab, o) == tab
TermLess(a, b) == FALSE
FunMFA(x) == [v |-> x]
HasTerminate == {}
TimerKinds == {}
KindBudget(k) == 0
HandleContinue(p, arg, s, h) == OExit(TAtom("undef"), "")
HandleTerminate(p, reason, s, h) == ORet(TAtom("ok"), h, "")
HandleEvent(p, type, content, state, data, h) == OUnsup(0, "")
=============================================================================
