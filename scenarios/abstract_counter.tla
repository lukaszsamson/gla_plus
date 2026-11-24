-------------------------- MODULE abstract_counter --------------------------
(* What a counter is, written independently of any implementation: each    *)
(* client's increment is counted exactly once, one at a time.              *)
EXTENDS Naturals

CONSTANT Cl
VARIABLES cnt, served

AInit   == cnt = 0 /\ served = {}
AInc(c) == c \notin served /\ cnt' = cnt + 1 /\ served' = served \cup {c}
ANext   == \E c \in Cl : AInc(c)
ASpec   == AInit /\ [][ANext]_<<cnt, served>>
=============================================================================
