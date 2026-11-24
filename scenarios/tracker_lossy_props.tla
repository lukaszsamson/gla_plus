------------------------- MODULE tracker_lossy_props -------------------------
(* The driver returns {{observer, peer, owner keys},                       *)
(*                     {observer, peer, owner clocks}}.                    *)
(* Replicas ask each other for transfers only when their clocks differ.    *)
(* So once all clocks are equal nothing will be repaired any more, and     *)
(* every replica must list exactly what is tracked: "k" and "peer-own".    *)
EXTENDS GlaKernel

Views  == Elem(Result(driver), 1)
Clocks == Elem(Result(driver), 2)
Truth  == TList(<<TBin("k"), TBin("peer-own")>>)

EqualClocks == Elem(Clocks, 1) = Elem(Clocks, 2) /\ Elem(Clocks, 2) = Elem(Clocks, 3)

NoSilentDivergence ==
  (Done(driver) /\ EqualClocks) => \A i \in 1..3 : Elem(Views, i) = Truth

TerminalObs == IF Done(driver) THEN TTup(<<Views, Bool(EqualClocks)>>) ELSE TAtom("$not_done")
=============================================================================
