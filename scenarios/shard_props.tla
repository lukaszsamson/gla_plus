----------------------------- MODULE shard_props -----------------------------
(* Three Phoenix.Tracker.Shard processes: owner, peer, obs. The properties *)
(* read the shards' own state: the server state `st` and the ETS tables    *)
(* in `heap`.                                                              *)
EXTENDS GlaKernel

Field(m, name) == m.m[TAtom(name)]
Presences(p)   == Field(st[p], "presences")

(* rows of the value table: {{topic, pid, key}, meta, tag} *)
Values(p)  == heap[p].tabs[Field(Presences(p), "values")].objs
PidRows(p) == heap[p].tabs[Field(Presences(p), "pids")].objs

Keys(p)   == [i \in 1..Len(Values(p)) |-> Elem(Elem(Values(p)[i], 1), 3)]
Listed(p) == [i \in 1..Len(Values(p)) |->
                TTup(<<Elem(Elem(Values(p)[i], 1), 3), Elem(Values(p)[i], 2)>>)]
(* what the diffs handed to the tracker module add up to *)
Seen(p)   == st[p].m[TAtom("tracker_state")].l

Shards == {owner, peer, obs}
\* "k" and "peer-own" as bytes
Truth  == <<TBin(<<107>>), TBin(<<112, 101, 101, 114, 45, 111, 119, 110>>)>>

EqualClocks ==
  \A p, q \in Shards : Field(Presences(p), "context") = Field(Presences(q), "context")

(* A shard asks for a transfer only when clocks differ, so with equal      *)
(* clocks nothing will be repaired: everybody must list what is tracked.   *)
Complete == \A p \in Shards : Keys(p) = Truth
NoSilentDivergence == (Done(driver) /\ EqualClocks) => Complete

(* The joins and leaves the application was handed add up to the table. *)
DiffsAddUp == \A p \in Shards : SortTerms(Seen(p)) = SortTerms(Listed(p))
NotificationsMatchState == Done(driver) => DiffsAddUp

(* The pid index has one row per value. *)
PidsAddUp == \A p \in Shards : Len(PidRows(p)) = Len(Values(p))
PidIndexMatchesValues == Done(driver) => PidsAddUp

TerminalObs ==
  IF Done(driver)
  THEN TTup(<<TTup(<<TList(Keys(obs)), TList(Keys(peer)), TList(Keys(owner))>>),
              Bool(EqualClocks), Bool(DiffsAddUp), Bool(PidsAddUp)>>)
  ELSE TAtom("$not_done")
=============================================================================
