------------------------ MODULE dbconn_deadline_props ------------------------
(* db_connection #357: c2 asks for the connection with a deadline that has *)
(* passed by the time the connection can reach it (the scenario sees to    *)
(* that). It must not be granted the checkout.                             *)
EXTENDS GlaKernel

TerminalObs == [c \in Clients |-> IF Done(c) THEN <<"ok", Result(c)>>
                                  ELSE <<"exit", status[c].reason>>]

(* The client function returns :held only after Holder.checkout/3 gave it  *)
(* {:ok, ...}.                                                             *)
NoGrantAfterDeadline == ~(Done(c2) /\ Result(c2) = TAtom("held"))
=============================================================================
