---------------------------- MODULE dbconn_props ----------------------------
(* What every client ended with, and what the pool saw: its log of        *)
(* checkouts and of the ways the connection came back.                     *)
EXTENDS GlaKernel

TerminalObs == <<[c \in Clients |-> IF Done(c) THEN <<"ok", Result(c)>>
                                    ELSE <<"exit", status[c].reason>>],
                 State(pool)>>
(* A client may get a connection, an error, or see the proxy go away. It   *)
(* must not crash with badarg, which is an ETS call on a table that is     *)
(* gone, outside any `try`.                                                *)
NoBadarg == \A c \in Clients : Alive(c) \/ Done(c) \/ status[c].reason # TTup(<<TAtom("badarg"), TList(<<>>)>>)
=============================================================================
