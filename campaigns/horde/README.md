# Two replicas of Horde

`Horde.Registry` and `Horde.DynamicSupervisor` 0.10.0 (delta_crdt 0.6.6, merkle_map 0.2.2, from
hex, with the hashes of `project/mix.lock`), each on two nodes, checked from their own code and
repeated on real nodes. Run from the root of GLA+; `28` is Elixir 1.20.5 on OTP 28.5.0.11, `29`
is Elixir 1.21.0-rc.0 on OTP 29.2.1.

```sh
sh campaigns/horde/run.sh 28                        # all scenarios, then the mutants
sh campaigns/horde/run.sh 28 reg_handover sup_down  # some
sh campaigns/horde/one.sh 28 sup_down "$PWD/_gla/horde/28/mutants/no_takeover"
elixir campaigns/horde/beam/heal_children.exs       # two real nodes; one script for each finding
HORDE_PATH=/path/to/horde elixir campaigns/horde/beam/handover.exs    # another version of Horde
WINNER=left sh campaigns/horde/one.sh 28 reg_conflict                 # the left side wins conflicts
sh campaigns/horde/build_main.sh 28 /path/to/horde                    # that version in the model:
sh campaigns/horde/one.sh 28 named_down "$PWD/_gla/horde/28/main"
```

`one.sh` uses the builds that `run.sh` makes, so run `run.sh` for that release once first.

`TLC_TIMEOUT` (600 s) limits each of the two searches of a check, `WORKERS` (2) is their threads.
Everything that is built or reported goes to `_gla/horde/28` or `29`: a report with the trace for
each check, and `summary.txt`. The campaign is outside the tests, the gates and the matrix.

## What is checked, and from where

Every scenario has two nodes, `left` and `right`, that stop, are cut and are connected again only
when a client says so.

Two replicas started with `Horde.Registry.start_link/1` translate and run, but the search does not
finish (`reg_start_two`). So the other scenarios begin **after the start**: `HC.WarmCrdt`,
`HC.WarmReg` and `HC.WarmSup` give the servers the state of two replicas that are members of each
other and in sync, and hand every later message to Horde's and delta_crdt's own callbacks.
`beam/warm.exs` compares those states with two real replicas, field by field. What differs: on the
real nodes both have written each `:member` entry (here one has), and the real supervisor keeps
options in `supervisor_options` that are not read later. The start of two registries, one
after the other, is covered in two parts (`reg_start_alone`, `reg_join`, below). **Not covered: faults
while they start, two that start at the same time, and the start of two supervisors.**

The clock is quiet: a sleep is over when no process has anything left to do. The 300 ms timer of
the CRDT (`causal_crdt.ex`, `Process.send_after(self(), :sync, _)`) never fires; clients send that
`:sync` themselves, as often as the scenario says. A PASS is for that number of syncs, at those
points.

### What is replaced

| in the place of | is | left out |
| --- | --- | --- |
| `:telemetry.execute/3` | `:ok` | handlers |
| `:rand.uniform/1` | the node and a counter | two equal ids |
| `System.monotonic_time/1` | a counter for each process, 1000 higher on `right` | the other order within one check: of two concurrent writes that of `right` always wins, or with `WINNER=left` that of `left` |
| `MerkleMap` (`put/3`, `delete/2`, `update_hashes/1`, `prepare_partial_diff/2`, `continue_partial_diff/3`) | a map, compared in one round | rounds of the hash tree, changes between them, collisions |
| `Horde.UniformDistribution` | `HC.Place`, through Horde's own option: the child names its node | the hash ring |
| the telemetry poller of the supervisor | not started | |

Clocks of two VMs have different origins, so on real nodes too one side wins every conflict. Which
one is chance. The scenarios were run with `right` as that side and again with `left`.

Bounds: `max_int` 1,000,000, `max_stack` 48, `max_mailbox` 12, `max_spawns` 8 (`sup_down` 10,
`sup_stop` 11, `sup_cut` and `own_cut_*` 14, `named_*` 18). None was reached in a PASS.

## Results

"finished" means that every run within the assumptions above was explored. A search that did not
finish is not a pass. For those, 100 random runs (seed 1) were tried as well: these can find a
counterexample and prove nothing when they do not.

| scenario | question | result | finished | states | s | random runs | OTP 29 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `reg_idle` | two replicas, one sync on each side | PASS | yes | 218 | 4.3 |  | same |
| `reg_conflict` | both sides register a name, then sync: one owner is left, both nodes find it, the loser is told | PASS | yes | 63732 | 61.4 |  | same |
| `reg_conflict_race` | the same, with the syncs while they register | **not finished** | no |  | 402.2 | nothing found | same |
| `reg_conflict_update` | the same, and the loser updates its value in that moment | COUNTEREXAMPLE | stops at the first | 37337 | 53.0 |  | same |
| `reg_handover` | a name given up and taken by another process between two syncs: nobody is ended | COUNTEREXAMPLE | stops at the first | 6053 | 20.7 |  | same |
| `reg_handover_slow` | the same, with a sync in between | PASS | yes | 5628 | 14.9 |  | same |
| `reg_foreign` | a process that does not own the name unregisters it: the owner keeps it | COUNTEREXAMPLE | stops at the first | 1203 | 10.4 |  | same |
| `reg_death` | the owner is killed: the name is gone on both nodes | PASS | yes | 1705 | 10.7 |  | same |
| `reg_down` | the owner's node stops: the name is not found and can be registered again | PASS | yes | 2038 | 11.4 |  | same |
| `reg_cut` | a cut, both sides register the name, connected again: as `reg_conflict` | PASS | yes | 39248 | 41.2 |  | same |
| `reg_auto` | `members: :auto`, a cut, connected again: both nodes find the name | **COUNTEREXAMPLE** | no |  | 402.0 | COUNTEREXAMPLE | same |
| `reg_start_one` | the real start, one replica; no law | PASS | yes | 20603 | 14.4 |  | same |
| `reg_start_two` | the real start, two replicas; no law | **not finished** | no |  | 406.9 | nothing found | same |
| `sup_idle` | two replicas; no law | PASS | yes | 553 | 5.7 |  | same |
| `sup_terminate_remote` | a child on the other node is terminated: runs nowhere, listed nowhere | PASS | yes | 2138 | 13.9 |  | same |
| `sup_terminate_local` | the same, a child on this node | PASS | yes | 1339 | 14.0 |  | same |
| `sup_pid_rows` | the same: no row is left in either table | COUNTEREXAMPLE | stops at the first | 1339 | 21.3 |  | same |
| `sup_down` | the child's node stops: exactly one new child on the other node | PASS | yes | 2080 | 13.9 |  | same |
| `sup_cut` | a cut, connected again: no more than the two children of the cut | **COUNTEREXAMPLE** | no |  | 337.1 | COUNTEREXAMPLE | same |
| `sup_cut_orphans` | the same: every listed child can be terminated | **COUNTEREXAMPLE** | no |  | 325.8 | COUNTEREXAMPLE | same |
| `sup_stop` | the child's replica is stopped in order: exactly one new child | **not finished** | no |  | 402.4 | nothing found | same |
| `sup_lost` | the other node stops while it starts a child for `start_child/2`: the caller gets an answer | COUNTEREXAMPLE | stops at the first | 2591 | 19.3 |  | COUNTEREXAMPLE, 2648 |
| `sup_lost_any` | the same, a cut at any moment | **COUNTEREXAMPLE** | no |  | 408.2 | COUNTEREXAMPLE | same |

The limit was 200 s for each search on 28 and 100 s on 29. "s" is the time of both searches on 28;
times are those of a shared laptop, four threads, and rough. The column 28 was run with GLA+ 1062b94,
29 with step 207 (9cd6615). The searches that finish were repeated on 28 with step 207: the same
results, and the same numbers of states but for `sup_lost`, which stops at the first counterexample.

With step 209 the stub of `Application.get_env/3` and three detours are gone: `lookup/2` asks for the
name before the node stops in `reg_down`, `Horde.ProcessesSupervisor` gets `shutdown:` and `type:`, and
`Horde.SignalShutdown.child_spec/1` is used as it is. `reg_down`, `reg_start_one`, `reg_start_two` and
all `sup_*` were run again on 28 (200 s for each search): the same results, and the same numbers of states
but for `reg_down` (2078 for 2038: one more `:erpc` call) and `sup_lost` (2536, the first
counterexample). There is no configuration (no `app_env:`), so delta_crdt has its default.

### Is every running process known to a supervisor?

`GlaPlus.Laws.no_orphan_workers` (step 212): when a run has ended, every living process that it
started is a server of a replica or a child in the `processes_by_id` of one of them, which is
what `terminate_child/2` goes by, and every child in those tables is alive. The scenarios `own_*` ask only this.

| scenario | the same as | result | finished | states | s |
| --- | --- | --- | --- | --- | --- |
| `own_terminate_remote` | `sup_terminate_remote` | PASS | yes | 2138 | 18.6 |
| `own_terminate_local` | `sup_terminate_local` | PASS | yes | 1339 | 13.8 |
| `own_down` | `sup_down` | PASS | yes | 2080 | 25.4 |
| `own_cut_left` | `sup_cut`, nothing terminated; the left side's changes first | **COUNTEREXAMPLE**: two orphans, one of them the original | random runs (not finished in 200 s) | | 24.1 |
| `own_cut_right` | the right side's changes first | **COUNTEREXAMPLE**: the original | random runs | | 19.4 |
| `own_stop` | `sup_stop`, from a child that runs already | nothing found in 1000 random runs | no (see below) | | 579.2 |

The law finds findings 1 and 3 without being told what to look for, and it passes where the campaign's
own laws pass. `own_cut_left` and `own_cut_right` differ only in whose changes come first after
the cut, and give the two outcomes of the real nodes: when the left side's come first, four copies run and two of
them are orphans; when the right side's do, two run and the original is the orphan.

### A child with a name: registry and supervisor in one model

`named.ex`: both servers of both kinds on each node, and the child of finding 2. `{:via, ...}` names
are written out: `Horde.Registry.lookup/2` in the process that starts the child, `register/3`
in the child's `init/1`. The model then has the lookup and the registration of a `:via` start, not what
`:gen` does around them. Since step 213 GLA+ calls the functions of a `{:via, module, name}` name
of a module of the scenario, as `:gen` does. `named.ex` has not been rewritten to use that, so the
results below are those of the written-out form.

| scenario | question | 0.10.0 | main |
| --- | --- | --- | --- |
| `named_down` | the child's node stops: one new child runs | PASS, 19386 states, 88 s | **COUNTEREXAMPLE**, 3605 states: none (finding 2) |
| `named_cut_left` | a cut, connected again, the left supervisor's changes first; the child ran on the right: no orphan | **COUNTEREXAMPLE** (random run, finding 3) | **COUNTEREXAMPLE** (random run) |
| `named_cut_right` | the same, the right supervisor's changes first | nothing found in 100 random runs | **COUNTEREXAMPLE** (random run) |
| `named_cut_mirrored` | the child ran on the left, the right supervisor's changes first | **COUNTEREXAMPLE** (random run) | |
| `named_cut_one` | as `named_cut_left`: one child is listed | nothing found in 100 random runs | |

For 0.10.0 the one copy that is left is the one that was started during the cut. The other supervisor,
for which its node is still `:dead`, removes its entry; the start gives `:ignore`, since the name is taken, and
no entry is written. It takes the changes of the side with the copy to come first. On main the start
during the cut fails already (finding 2), its entry is gone, and when the nodes are connected again the original loses its
row on its own node: an orphan in either order.

So which side ran the child does not matter, only whose changes come first. That fits the
rounds of finding 3 on 0.10.0, which lose the child on the right only: the script starts the left replica
first, so its sync timer is the one ahead. The order was not measured on the real nodes.

### The searches that did not finish, in parts

| scenario | question | result | states | s |
| --- | --- | --- | --- | --- |
| `reg_race_left` | `reg_conflict_race` with one sync, of the left side, while both register | PASS | 239939 | 288.4 |
| `reg_race_right` | the same, one sync of the right side | PASS | 547495 | 456.6 |
| `reg_start_alone` | the real start of the first registry, with nobody to talk to | PASS | 17809 | 35.3 |
| `reg_join` | the start of the second one alone, without the syncs afterwards | PASS (not in 580 s) | 2030060 | 1307.8 |
| `reg_start_beside` | the real start of the second one beside a first one in that end state, a sync on each side, a name of the left side found by both | **not finished** in 580 s; nothing found in 1000 random runs | 568293 seen | |
| `sup_child` | `sup_stop` up to the stop: a child is started and both know it | PASS | 1363 | 21.8 |
| `sup_stop_warm` | `sup_stop` from there | **not finished** in 1500 s; nothing found in 1000 random runs | 529840 seen in 580 s | |

The parts of a start or a stop fit when the state at the end of the first is the one that the second begins with. Both
first parts have one end only, and it is the same as the state that is made for the second part
(`reg_warm_alone`, `sup_child_warm`), apart from pids, ids, time stamps and the replica's own
supervisor, which the made state does not always have. `HC.Sup.known_to_both/1` says what is compared.
`reg_join` ends in one state too, that of the made pair after its first sync (`reg_warm_both`) but for one thing: the left
CRDT does not monitor the right one yet, which its next sync does. So the start of two registries, one
after the other and without a fault, is proven to lead to where the other scenarios begin.

The first form of `reg_race_left` failed, and the law was too strict: when the other side's name arrives before
a process registers it, `register/3` answers `{:error, {:already_registered, pid}}`, and nobody
is ended. `loser_told_or_refused/3` allows that. The hundred random runs of `reg_conflict_race`
had not met it.

`reg_conflict_race` (both sides sync, twice, while both register; four threads, 1800 s), `reg_start_two`
and `sup_stop` as a whole are **not finished** still. 1000 random runs of each of the first two, with the corrected law, found
nothing; that proves nothing. With one side's sync at a time the race is proven, for `right` as the
winner. Of `sup_stop` the first part is proven; the stop itself, with the takeover on the other node at the same
time, does not fit.

### The other side wins

With `WINNER=left` these were run again: every scenario of the table of results that has a law and
a result, `own_down`, `own_cut_*`, `named_*` but `named_cut_mirrored`. The results are the same but for
`reg_conflict_update`, which passes (14199 states), as it must: it changes the value of the left side's
owner, which now wins. `reg_conflict_update_left` changes that of the right side's, and gives
finding 7 mirrored (one_owner/3, 22739 states): both dead, or the winner without a name.

States with `left` as the winner, where they differ: `reg_conflict` 64310, `reg_cut` 41554, `sup_lost` 2422
(the first counterexample). In `named_cut_left` the winner makes no difference: the copy's registration was
written by a replica that knew of the original's, so it is no conflict of two concurrent writes.

### Mutants

One change to Horde's source for each law that passes; it must fail.

| scenario | mutant | result | states | OTP 29 |
| --- | --- | --- | --- | --- |
| `reg_conflict` | `no_conflict_exit` | COUNTEREXAMPLE (one_owner/3) | 33716 | same |
| `reg_conflict` | `conflict_untold` | COUNTEREXAMPLE (loser_told/3) | 63732 | same |
| `reg_cut` | `no_conflict_exit` | COUNTEREXAMPLE (one_owner/3) | 38600 | same |
| `reg_handover_slow` | `unregister_kept` | COUNTEREXAMPLE (all_live/2) | 3912 | same |
| `reg_death` | `dead_kept` | COUNTEREXAMPLE (result_in/3) | 1387 | same |
| `reg_down` | `lookup_dead` | COUNTEREXAMPLE (NoCrash) | 1985 | same |
| `reg_foreign` | `fixed_unregister` | PASS | 2581 | same |
| `sup_terminate_remote` | `terminated_kept` | COUNTEREXAMPLE (terminated/2) | 1538 | same |
| `sup_terminate_local` | `terminated_kept` | COUNTEREXAMPLE (terminated/2) | 1042 | same |
| `sup_pid_rows` | `fixed_pid_row` | PASS | 1341 | same |
| `sup_down` | `no_takeover` | COUNTEREXAMPLE (result_in/3) | 1708 | same |
| `sup_down` | `double_takeover` | COUNTEREXAMPLE (result_in/3) | 2932 | same |
| `own_terminate_remote` | `terminated_kept` | COUNTEREXAMPLE (a dead child) | 1538 | not run |
| `own_terminate_local` | `terminated_kept` | COUNTEREXAMPLE (a dead child) | 1042 | not run |
| `own_down` | `old_entry_kept` | COUNTEREXAMPLE (a dead child) | 2209 | not run |
| `own_down` | `takeover_unrecorded` | COUNTEREXAMPLE (an orphan) | 1858 | not run |
| `reg_race_left` | `no_conflict_exit` | COUNTEREXAMPLE (one_owner/3) | 229188 | not run |
| `named_down` | `lookup_raises` | COUNTEREXAMPLE (result_in/3) | 4152 | not run |

`reg_idle`, `sup_idle` and `reg_start_one` have no law of their own (no crash, no deadlock), and
nothing here shows that they could fail. What `sup_stop` and `reg_conflict_race` ask is
**unproven**: neither search finished. Two parts of `reg_conflict_race` are proven, see above.

## Findings

The real nodes are two `:peer` nodes on 127.0.0.1, OTP 28.5.0.11. On OTP 29.2.1 every script but
`warm.exs` and `lookup_after_stop.exs` was run once, with 0.10.0 (finding 2: with main), and showed the same.
"main" is Horde's branch `main`
at `adb6a25e14` (2026-12-22). "Not in the tracker" is a search of the titles of Horde's issues and
pull requests on 2026-12-29, and may have missed one.

### 1. After a cut, Horde starts more copies, and some cannot be stopped (bug)

`sup_cut`, `sup_cut_orphans`, `own_cut_left`, `own_cut_right`; `beam/heal_children.exs`: one child, a cut of 1.5 s.

A child runs once on each side of a cut; that is documented. When the nodes are connected again
Horde starts **two more**, so four run: 3 rounds of 3 on 0.10.0, and on main. The model gives the same four.
Two of them, the original included, are listed by `which_children/1`, yet `terminate_child/2`
answers `{:error, :not_found}` on both nodes. They run until their node stops.

Two causes in `dynamic_supervisor_impl.ex`. `handoff_processes/1` runs at each change of a member's
status, over rows not yet up to date, and takes the children of a member still marked `:dead` once
more. And when the entry of a child is removed by the other side, `update_process/2` removes the
row and leaves the process.

The documentation disagrees with itself: the guide on eventual consistency says that duplicates
are ended automatically after a partition, the changelog of 0.8.0 that this is left to
`Horde.Registry`. Neither says that healing starts more. Closed issues that look related: #186, #207.

### 2. On main, a named child is not started again when its node stops (bug, not in a release)

`named_down` with the beams of main; `beam/heal_named.exs 2 nocut loaded`, `beam/lookup_after_stop.exs`. The setup of Horde's guide: the
child has a name in `Horde.Registry`, and `:ignore` is returned when the name is taken. No cut is needed.

| all modules loaded, no cut, the child's node stops | started again on the other node |
| --- | --- |
| 0.10.0 | 4 of 4 |
| main | **0 of 4** |
| main, `members: :auto` | 9 of 14 |

On main `Horde.Registry.lookup/2` raises `Horde.Registry.LookupError` (`:noconnection`) for a name
whose owner was on a node that is no longer connected; 0.10.0 gives `[]`. The new documentation of
`lookup/2` announces the raise. What it does to the supervisor is not announced: a start with a
`:via` name begins with that lookup, so it fails, `handoff_processes/1` has already deleted the
child's entry, and nobody tries again.

It is easy to miss in a test. `process_status/3` in `registry.ex` asks `function_exported?/3` about
the transport module, which says false until that module is loaded, and the way taken then counts the
process as dead. So where modules are loaded when first called, the first lookup of a remote name gives `[]` and later ones raise. A release loads all modules
at boot. With `:auto` the member is removed at about the same time, and the order decides.

### 3. After a cut, a named child can be supervised by nobody (bug)

`named_cut_left`; `beam/heal_named.exs`, with the cut. One copy is left, as documented. But it can be in neither
supervisor's table, and then it is not started again when its node stops:

| lost when its node stops | child on the left | child on the right |
| --- | --- | --- |
| 0.10.0 | 0 rounds of 8 | 7 of 8 |
| main | 8 of 8 | 8 of 8 |
| either, without the cut (modules not loaded before) | 0 of 4 | 0 of 4 |

When the nodes are connected again, `handoff_processes/1` deletes the child's entry and starts the
child; the registry still finds the old process, the start gives `:ignore`, and `add_children/2`
writes no entry. A log of all starts and the dumped tables show this for the child on the right. On main
with the child on the left both supervisors do list it after the cut; it is lost by finding 2, the log has the
`LookupError`.

### 4. Giving a name up kills the process that gave it up (bug)

`reg_handover`; `beam/handover.exs`. One process unregisters a name and another one on the same node
registers it, both between two syncs. The other replica sees only that the owner has changed, takes
it for a conflict, and ends the first process with `:name_conflict`. That process no longer has the
name, and loses its other names with its life. With a sync between the two (`reg_handover_slow`; 1 s
on real nodes) nothing happens. 0.10.0 and main. Not in the tracker.

### 5. start_child/2 waits forever when the connection goes (bug)

`sup_lost`, `sup_lost_any`; `beam/lost_call.exs`. A child that belongs to the other node is started there by a
message, and the caller waits without a limit for the answer of a process that it does not monitor.
If the node or the connection goes meanwhile, nobody answers: still waiting 20 s after the cut,
with the member long `:dead` for the local supervisor, and 10 s after the nodes were connected again.
`sup_lost` stops the node, `sup_lost_any` and the script cut the connection. 0.10.0 and main. #233 is the
same wait, closed.

### 6. Anyone can unregister a name (bug)

`reg_foreign`; `beam/foreign_unregister.exs`. `Horde.Registry.unregister/2` called by a process that
does not own the name removes the owner's entry on both nodes. The documentation refers to
`Registry.unregister/2`, which leaves it. 0.10.0 and main. The mutant `fixed_unregister` compares the
pid first and passes. Not in the tracker.

### 7. A conflict can leave the name without an owner, or both owners dead (bug, fixed on main)

`reg_conflict_update`; `beam/update_in_conflict.exs`. The process that is about to lose a conflict
calls `update_value/3` in that moment. The model has runs in which the winner lives on without a
name on either node, and runs in which both end. On real nodes:

| | OTP 28, 0.10.0 | OTP 29, 0.10.0 | OTP 28, main |
| --- | --- | --- | --- |
| order forced with `:sys.suspend/1`: winner without a name | 10 of 10 | 10 of 10 | 0 of 10 |
| not forced, the loser updates all the time: both dead | 2 of 40 | 1 of 10 | 0 of 30 |
| not forced: winner without a name | 0 of 40 | 3 of 10 | 0 of 30 |

The machine was busy with TLC in most of these rounds. #250 is the same outcome on one node.

### 8. With `members: :auto` a short cut empties the registry (known, fixed on main)

`reg_auto`; `beam/auto_heal.exs`. After the cut no name is found on either node, while the owners are
alive. That is #291: 0.10.0 has it, main does not. Not a new finding.

### 9. Each terminated child leaves a row behind (bug)

`sup_pid_rows`; `beam/pid_rows.exs`. `terminate_child/2` does not remove the child's row from
`process_pid_to_id`: 1000 children started and terminated, 1000 rows. 0.10.0 and main. The mutant
`fixed_pid_row` removes it and passes. Not in the tracker.

### Documented, or the campaign's law was too strict

- Two children during a cut: documented.
- The loser of a conflict ends with `{:name_conflict, {name, value}, registry, winner}`: documented,
  and it holds in the scenarios `reg_conflict` and `reg_cut`.
- `count/1` still counts the names of a node that has stopped, `lookup/2` does not find them (#136).
  `reg_down` first asked for 0 and now expects 1.
- `lookup/2` on the node of a registration can miss it for a moment. Known; the clients wait for it.

## Gaps of the kernel

Each has a scenario in `gaps/`: `mix gla.check campaigns/horde/gaps/NAME.exs`.

| gap | what Horde does | instead |
| --- | --- | --- |
| `phash2` | the hash of a term of the run (`:erlang.phash2/1,2`): merkle_map, libring | stub, `HC.Place` |
| `bits` | a bitstring that is not whole bytes, matched bit by bit: `merkle_tree_impl.ex` | stub |

Closed by step 209 (`docs/STEP41.md`), and removed from `gaps/`: `erpc_then_stop` (a false alarm:
an `:erpc` worker that had returned counted as crashed once its node stopped), `get_env`,
`start_option` and `genserver_child`. Names made of strings, and functions called through `apply/3`, have to be
declared (`atoms/0` and `callbacks/0` in `registry.ex` and `supervisor.ex`); that is not a gap.

## Not covered

- Faults while replicas start, two that start at once, the start of two supervisors, `set_members/2` with other members. Three nodes.
- A registry and a supervisor together, but for one child with one name; a cut of theirs only by random runs.
- Syncs at other times than the scenarios', and more of them. Only `reg_race_left` and
  `reg_race_right` let one overlap with registrations; `reg_conflict_race`, with two, did not finish.
- The hash ring, `Horde.UniformQuorumDistribution` and loss of quorum (#296, fixed on main),
  `process_redistribution: :active`, `proxy_message_ttl`.
- The hash tree of merkle_map and `max_sync_size`.
- Children that crash and are restarted, `max_restarts`, children with children, listeners, `meta`,
  `select/2`, `dispatch/3`.
- Graceful stop on real nodes is `beam/stop_replica.exs`: exactly one child on the other node, 15 rounds of 15 (OTP 29: 20 of 20). From
  reading, a `get_diff` that is answered while the replica stops could start the child twice; that
  was neither found nor excluded.
