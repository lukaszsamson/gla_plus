---------------------------- MODULE counter_props ----------------------------
(* The property of the counter example: when every client has finished,    *)
(* every increment was counted. The same file is used for the client with  *)
(* the bug and for the repaired one.                                       *)
EXTENDS GlaKernel

CounterValue == IntOf(State(counter))

AllDone == \A c \in Clients : Done(c)

NoLostIncrement == AllDone => CounterValue = Cardinality(Clients)

(* What a finished run is reported with: the value of the counter. *)
TerminalObs == CounterValue
=============================================================================
