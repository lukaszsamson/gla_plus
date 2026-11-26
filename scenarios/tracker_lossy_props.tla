------------------------- MODULE tracker_lossy_props -------------------------
(* The driver returns {{observer, peer, owner keys},                       *)
(*                     {observer, peer, owner clocks},                     *)
(*                     {observer, peer, owner audit}}                      *)
(* an audit being {what the reported diffs add up to, what is listed,      *)
(*                 rows in the pid index, rows in the value table}.        *)
EXTENDS GlaKernel

Views  == Elem(Result(driver), 1)
Clocks == Elem(Result(driver), 2)
Audit(i) == Elem(Elem(Result(driver), 3), i)
\* "k" and "peer-own" as bytes
Truth  == TList(<<TBin(<<107>>), TBin(<<112, 101, 101, 114, 45, 111, 119, 110>>)>>)

EqualClocks == Elem(Clocks, 1) = Elem(Clocks, 2) /\ Elem(Clocks, 2) = Elem(Clocks, 3)

(* Replicas ask each other for transfers only when their clocks differ.    *)
(* So once all clocks are equal nothing will be repaired any more, and     *)
(* every replica must list exactly what is tracked: "k" and "peer-own".    *)
NoSilentDivergence ==
  (Done(driver) /\ EqualClocks) => \A i \in 1..3 : Elem(Views, i) = Truth

(* An application that folds the joins and leaves it is handed (as         *)
(* Phoenix.Presence clients do) ends up with what the replica lists:       *)
(* the same keys with the same metadata, each once.                        *)
DiffsAddUp == \A i \in 1..3 : Elem(Audit(i), 1) = Elem(Audit(i), 2)
NotificationsMatchState == Done(driver) => DiffsAddUp

(* The pid index (a duplicate_bag) has one row per value. *)
PidsAddUp == \A i \in 1..3 : Elem(Audit(i), 3) = Elem(Audit(i), 4)
PidIndexMatchesValues == Done(driver) => PidsAddUp

TerminalObs ==
  IF Done(driver)
  THEN TTup(<<Views, Bool(EqualClocks), Bool(DiffsAddUp), Bool(PidsAddUp)>>)
  ELSE TAtom("$not_done")
=============================================================================
