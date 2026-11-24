------------------------------ MODULE GlaCode ------------------------------
(* HAND-WRITTEN reference model of test/fixtures/counter_fixed.ex (step 0).      *)
(* It has the shape the compiler is expected to generate.                  *)
EXTENDS GlaTerm

CONSTANTS srv, a, b

Procs   == {srv, a, b}
Servers == {srv}
Clients == {a, b}

Resolve(t) == IF IsPid(t) /\ PidOf(t) \in Procs THEN PidOf(t) ELSE "noproc"

\* Counter.init/1                                   counter_fixed.ex:4
S1(self, e, r) == ORet(TTup(<<TAtom("ok"), e.n>>), "counter_fixed.ex:4")

\* CounterFixed.handle_call/3                       counter_fixed.ex:5
EHandleCall(self, req, from, n) ==
  IF req = TAtom("inc")
  THEN LET s == BifAdd(n, TInt(1))
       IN  IF s.ok
           THEN ORet(TTup(<<TAtom("reply"), TAtom("ok"), s.v>>), "counter_fixed.ex:5")
           ELSE OExit(s.v, "counter_fixed.ex:5")
  ELSE OExit(TAtom("function_clause"), "counter_fixed.ex:5")

\* CounterFixedClient.increment/1                   counter_fixed.ex:11
S2(self, e, r) == OCall(e.pid, TAtom("inc"), "S4", <<>>, "counter_fixed.ex:11")
S3(self, e, r) == OUnsup(0, "")
S4(self, e, r) == ORet(r, "counter_fixed.ex:11")

Step(self, pc, e, r) ==
  CASE pc = "S1" -> S1(self, e, r)
    [] pc = "S2" -> S2(self, e, r)
    [] pc = "S3" -> S3(self, e, r)
    [] pc = "S4" -> S4(self, e, r)

InitFrame(p) ==
  IF p = srv
  THEN [pc |-> "S1", env |-> [n |-> TInt(0)], wait |-> [w |-> FALSE], ctx |-> [k |-> "init"]]
  ELSE [pc |-> "S2", env |-> [pid |-> TPid(srv)], wait |-> [w |-> FALSE], ctx |-> [k |-> "script"]]

HandleCall(p, req, from, s) == EHandleCall(p, req, from, s)
HandleCast(p, req, s)       == OExit(TAtom("function_clause"), "counter_fixed.ex")
HandleInfo(p, msg, s)       == ORet(TTup(<<TAtom("noreply"), s>>), "counter_fixed.ex")
=============================================================================
