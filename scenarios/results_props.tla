---------------------------- MODULE results_props ----------------------------
(* Observes what every client ended with: its return value or exit reason. *)
EXTENDS GlaKernel

TerminalObs == [c \in Clients |-> IF Done(c) THEN <<"ok", Result(c)>>
                                  ELSE <<"exit", status[c].reason>>]
=============================================================================
