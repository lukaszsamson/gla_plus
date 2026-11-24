----------------------------- MODULE relay_props -----------------------------
(* The client believes that, having asked for the worker to be set, it     *)
(* then reads :set.                                                        *)
EXTENDS GlaKernel

ReadsWhatItSet == \A c \in Clients : Done(c) => AtomIs(Result(c), "set")

TerminalObs == [c \in Clients |-> IF Done(c) THEN Result(c) ELSE TAtom("$not_done")]
=============================================================================
