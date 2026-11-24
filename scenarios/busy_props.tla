------------------------------ MODULE busy_props ------------------------------
EXTENDS GlaKernel

(* The log the busy server ends with, newest entry first. *)
TerminalObs == Elem(State(busy), 2)

Worked == Done(worker) => AtomIs(Result(worker), "helped")

(* A probe, expected to be VIOLATED: it says the interleaving under test   *)
(* never happens. It reads a mailbox, which only a probe may do.           *)
IsCast(m) == m.k = "cast"
CastNeverWaitsBehindACall ==
  ~(frame[busy].wait.w /\ FirstMatchIdx(mbox[busy], IsCast) > 0)
=============================================================================
