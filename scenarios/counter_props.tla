---------------------------- MODULE counter_props ----------------------------
(* Independent property for the counter scenarios. The same file is used   *)
(* for the buggy and the repaired implementation.                          *)
EXTENDS GlaKernel

CounterValue == IntOf(State(srv))

AllDone == \A c \in Clients : Done(c)

(* The whole promise: when every client has finished, every increment was  *)
(* counted AND every client was told :ok.                                  *)
NoLostIncrement ==
  AllDone => /\ CounterValue = Cardinality(Clients)
             /\ \A c \in Clients : AtomIs(Result(c), "ok")

(* Printed once per terminal state, so the runner can collect outcomes.    *)
TerminalObs == CounterValue
=============================================================================
