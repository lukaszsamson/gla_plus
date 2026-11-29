---------------------- MODULE abstract_counter_by_hand ----------------------
(* The same abstract counter as test/support/abstract_counter.ex, written  *)
(* by hand: for `refines:` with the path of a file.                        *)
EXTENDS Naturals

CONSTANT max
VARIABLE cnt

Init == cnt = 0
Next == cnt < max /\ cnt' = cnt + 1
Spec == Init /\ [][Next]_cnt
bounded == cnt <= max
=============================================================================
