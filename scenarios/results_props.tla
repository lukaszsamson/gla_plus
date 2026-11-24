---------------------------- MODULE results_props ----------------------------
(* Observes what every client ended with: its return value or exit reason. *)
EXTENDS GlaKernel

TerminalObs == [c \in Clients |-> IF Alive(c) THEN <<"ok", Result(c)>>
                                  ELSE <<"exit", status[c].reason>>]
=============================================================================
