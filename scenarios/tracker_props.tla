---------------------------- MODULE tracker_props ----------------------------
(* Phoenix.Tracker: once heartbeats flow again, every node lists every     *)
(* presence that its owner node tracks. The driver returns                 *)
(* {asked, observer's keys, owner's keys}.                                 *)
EXTENDS GlaKernel

ObserverKeys == Elem(Result(driver), 2)
OwnerKeys    == Elem(Result(driver), 3)

(* The owner tracks "k"; the observer must list it. *)
ObserverListsLivePresence ==
  Done(driver) => \A i \in 1..Len(OwnerKeys.l) :
                    \E j \in 1..Len(ObserverKeys.l) : ObserverKeys.l[j] = OwnerKeys.l[i]

TerminalObs == IF Done(driver) THEN ObserverKeys ELSE TAtom("$not_done")
=============================================================================
