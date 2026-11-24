--------------------------- MODULE counter_refines ---------------------------
(* The generated model of a one-call-per-increment counter refines the     *)
(* abstract counter. The mapping reads the server's mailbox: a client has  *)
(* been served once it has issued its call and the request is no longer    *)
(* queued. That is the mapping author's responsibility; it relies on the   *)
(* kernel handling a request (dequeue, state, reply) in one action.        *)
EXTENDS counter_props

Requested(c) == refc[c] > 0
Queued(c)    == \E i \in DOMAIN mbox[srv] : mbox[srv][i].k = "call" /\ mbox[srv][i].from = c
ServedSet    == {c \in Clients : Requested(c) /\ ~Queued(c)}
Count        == IF State(srv) = NoneT THEN 0 ELSE CounterValue

Abs == INSTANCE abstract_counter WITH Cl <- Clients, cnt <- Count, served <- ServedSet
RefinesAbstractCounter == Abs!ASpec
=============================================================================
