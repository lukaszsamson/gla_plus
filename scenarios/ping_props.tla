------------------------------ MODULE ping_props ------------------------------
(* Every client that finishes was answered :pong.                           *)
EXTENDS GlaKernel

AllPonged == \A c \in Clients : Done(c) => AtomIs(Result(c), "pong")

TerminalObs == [c \in Clients |-> IF Done(c) THEN Result(c) ELSE TAtom("$not_done")]
=============================================================================
