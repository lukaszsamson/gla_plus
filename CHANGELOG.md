# Changelog

## Unreleased

- `mix gla.check --replay` for scenarios with `nodes:` (step 130; before:
  not written). The script starts real nodes, keeps what they send each
  other until the trace says that it arrives, and compares every step
  and the end with the trace; `REPRODUCED` is also said only if the law
  is false for what the nodes have. A trace that depends on an order the
  nodes do not have, on time, on a node that stops, or on `:global`,
  `:pg` or a `gen_statem` is refused with the step and the reason.
  Replay on one node is as it was.
- The real nodes that `GlaPlus.TwoNodes` and `GlaPlus.ThreeNodes` start
  listen on this machine only (127.0.0.1), and their cookie is drawn
  instead of fixed. Before, a node of a run listened on every interface
  with a cookie that is in this repository, so while it ran, anyone who
  could reach the machine could run code on it.
- A monitor of a process of another node is on its way to that node like
  a message, also when the process is there and without `async_signals`
  (step 129); so is the monitor of a `GenServer.call` or a
  `:gen_server.send_request` to a pid. Before, it was there at once when
  what its caller had sent to that process had arrived. So a link
  between the nodes that goes can take the message sent before the
  monitor, and a process that ends before the request arrives gives
  `:noproc`; real nodes show both
  (`test/step129_monitor_on_its_way_test.exs`).
- A link between processes of two nodes is one half at each end, and
  `Process.link/1` and `Process.unlink/1` are on their way to the other
  end like a message (step 128). Before, both ends changed at once, and
  with `async_signals: true` such a link stopped the check as
  unsupported. Real nodes show the runs that are new
  (`test/step128_links_between_nodes_test.exs`): a process that was
  unlinked still gets `:noconnection` when the nodes part before it has
  heard of that; one that was being linked gets nothing; a link made
  again is ended by the exit signal of the first one; a process hears
  from another one that the nodes have parted before its own
  `:noconnection` is in. A check with such a link has more states than
  before and can have more outcomes; one without has the same.
- `Process.exit/2` to a process of another node, with and without
  `async_signals` (step 128; before: unsupported). The signal is on its
  way in its place among the messages of its sender, and is lost when
  the link between the nodes goes first. A stop request
  (`GenServer.stop`) to a process of another node is still unsupported.
- A node can stop (`GlaPlus.Node.stop/1`) in a scenario with
  `async_signals: true` (step 128).
- `node_steps: :together` makes fewer states where a node has one
  process that can run (step 127): it takes its next message, begins a
  receive, sends to another node and asks for `Node.list/0` before all
  other steps. Where a link goes, or a timer of no time is started,
  with such a message on its way, the check is done again without this
  part (`stats.node_steps_far`). Group's scenarios of three nodes with
  one busy process each have 1.5 to 1.9 times fewer states than with
  the option before, and the large ones take 1.7 to 2 times less time;
  its scenarios of two nodes with a client beside a busy server gain
  nothing in time. Same verdicts and same ends of runs in
  the comparisons (`test/step127_fewer_deliveries_test.exs`); argued in
  `GlaKernel.tla`, not proved. The default is still `:apart`.
- A death does not wait any more for messages and requests that are on
  their way between two nodes, also without `async_signals` (step 126).
  So the last message of a process can be lost with the link behind its
  death; a server can end, and another take its name, while a request is
  on its way; the answer of a server that ends can be lost
  (`{:nodedown, node}`); and a message of one node can arrive after the
  `DOWN` of a process it has nothing to do with. Real nodes show each of
  these (`test/step126_last_message_test.exs`). A check that passed can
  find a counterexample now, and a scenario with nodes in which a
  process ends with messages on their way can have more states (two of
  Group's slow ones about three times as many). Without `nodes:` only
  the next two points change anything, and only with `async_signals`.
- `demonitor` while the `DOWN` is on its way: the monitor is still there
  (`:info` is `true`) and no `DOWN` comes. Before, the `DOWN` always
  arrived first. (On one node with `async_signals: true` too.) Nor does
  a call to another node wait for a `DOWN` on its way before it returns.
- Three orders the model had and the BEAM does not are gone: a message
  sent through an alias that ended before the message arrived could be
  received; the `DOWN` (or `EXIT`) of a process could overtake a message
  that process had sent to a name of the watcher's node (with
  `async_signals` only); the `:noproc` of a link to a process of
  another node that is gone always came at once.
- `GlaPlus.TwoNodes.run/5` takes `auto_connect: false`, as
  `GlaPlus.ThreeNodes.run/4` and scenarios do: the nodes are started
  with `-kernel dist_auto_connect never`, so a link that was cut is
  made again by `Node.connect/1` only.
- What another node is told of a death is on its way like a message,
  also without `async_signals` (step 124): the `DOWN` of a monitor and
  the exit signal of a link between processes of two nodes. A link that
  goes, or a node that stops, before it arrives makes it
  `noconnection` (a `GenServer.call` whose server ended exits with
  `{:nodedown, node}`), and other processes can run, and tell the
  watcher of the death, before it arrives. Real nodes show each of
  these (`test/step124_down_on_its_way_test.exs`). A check that passed
  can find a counterexample now. Signals inside one node, and
  scenarios without `nodes:`, are as they were.
- With `async_signals: true`, the `DOWN` message of a process that
  ended is lost when the link between the two nodes goes while it is
  on its way, and the watcher gets `noconnection` (step 122; before,
  it arrived with the reason of the death after the link was gone).
  Real nodes show it (`test/step122_down_in_transit_test.exs`). A
  `GenServer.call` to another node whose server ended can so exit with
  `{:nodedown, node}`. (Without `async_signals` too since step 124,
  above.)
- `node_steps: :together` stays on for a scenario that sends to or
  monitors a name of another node (`{name, node}`) or monitors a pid
  of another node whose process is gone. Since such a signal is looked
  up when it arrives, a run with one was checked again with the steps
  apart, and Group's scenarios (the shards send to `{shard, node}`)
  had lost what the option saved. The steps taken together or first
  change no name and end no process, so the look-up reads the same;
  argued in `GlaKernel.tla`, and compared on the two- and three-node
  tests (same verdicts, same ends of runs). A call to another node
  still falls back.
- `GlaPlus.Laws.agreed_owner/4`: every instance names the same owner
  for a key, that owner is a living process, and it is one of the
  processes that may own (`converges/3` of the owner and "the agreed
  value is alive" in one law). Modes as `exactly_one/3`.
- Laws for calls between nodes: `GlaPlus.Laws.at_most_once/2` (what
  the scenario counts as done is not more than the different requests
  it makes, also when a caller asks again after `nodedown` or a
  timeout), `answered_agrees/3` (what a caller was answered agrees
  with the server's state; a caller without an answer is held to
  nothing) and `covers_unanswered/4` for `cover:` (a caller without an
  answer was seen with the request handled, or not handled).
- An entry `{GlaPlus.Laws.Distributed, :name, args}` whose name is not
  a law, or that has another number of arguments than the law, is an
  `ArgumentError` when the scenario is made; so are an unknown option
  of a law (the message lists the options it takes) and a process of
  `agreed_owner/4`, `answered_agrees/3` or `covers_unanswered/4` that
  the scenario does not have.

## 0.1.0-beta.1

The first release. GLA+ is a research prototype: a pass is a bounded
check of one scenario under the assumptions the result lists, not a
proof.

### What it does

- Reads the Core Erlang of unmodified Elixir and Erlang modules from
  their debug info and translates it to TLA+ on a hand-written runtime
  (`priv/tla/GlaKernel.tla`); TLC 1.7.4 explores every order of the
  processes' steps. `tla2tools.jar` is fetched on first use and checked
  against a pinned SHA-256; a JDK 11 or newer is needed.
- Scenarios are plain data (`GlaPlus.Scenario`), run with
  `GlaPlus.Check.run/1` or `mix gla.check`. Six results:
  counterexample (with a trace), pass (exhaustive or not, and why
  not), unsupported, inconclusive, no violation found (a random
  search found nothing: not a pass), and not covered (an entry of
  `cover:` that no run reached: not a pass). Each result lists its
  assumptions.
- Properties as Elixir functions of a view of the state (`invariants:`,
  `finally:`, `observe:`), generic checks by name (`:one_outcome`,
  `:no_stray_messages`, `:no_leftover_processes`, `:no_leftover_locks`,
  and others), refinement of an abstract specification written with
  TLX or in TLA+ (`refines:`), and predicates in TLA+ (`props:`).
- Laws a library ships for its users' code (`GlaPlus.Laws`).
- Random search (`search: {:random, runs: N, depth: D, seed: S}`, `mix
  gla.check --random N [--depth D] [--seed S]`): TLC's simulation mode
  for a scenario whose states do not end in the time there is. A
  violation is a counterexample like any other; finding none is
  `:no_violation_found`, never a pass. `checks: [:one_outcome]`,
  `properties:` and `refines:` are refused with it. How many runs and
  how deep, as measured on three known violations: the guide "What a
  result means" (steps 106 and 112).
- Laws for programs on several nodes (step 107): property entries
  `{Module, :function, args}`, and `GlaPlus.Laws.converges/3`,
  `at_most_one/3`, `exactly_one/3`, `ends_linked/1`,
  `live_owner_kept/4`, `owners/3`, `partition_heals/3`; the view has
  `down` and `pids`; the checks `:no_stale_incarnation` and
  `:no_dead_pids_in_tables`.
- `GlaPlus.Laws.holders_alive/3`: no instance names a process that has
  ended as a holder (the fence between the incarnations of a node);
  used in step 111's checks of Group across two halts of a node, a
  journal or snapshot repair, and a shard killed and started again
  (docs/STEP41.md).
- Crash points (step 108): `ets_steps: :owner` (a write of a table
  with an heir by its owner ends a step), `yield_after:` (the return of
  the listed functions ends a step) and `extra_steps_in:` (only these
  processes get them), for a kill between two writes or two requests.
- Names a scenario gives are checked (step 113): every node and
  process a law of `GlaPlus.Laws` is given is one of the scenario's
  (and a process is on the node it is listed under), so a misspelt
  name is an `ArgumentError`, not a law that passes because it found
  nothing to look at; a predicate of `at_most_one/3` or
  `exactly_one/3` that returns no boolean stops the check as
  unsupported; a stub of a function that does not exist is refused.
- `cover:` and `cover_finally:` (step 116): predicates of the view that
  some reachable state (some end of a run) must make true, so that a
  law cannot pass because the situation it is about never came. Every
  result lists each entry as reached, not reached, not reached within
  the bounds or not known; a check that would have passed with an entry
  not reached is the sixth result, `:not_covered` (`NOT COVERED`, exit
  status 2, not taken by `GlaPlus.Laws.check!/2`). A predicate that
  raises or returns no boolean stops the check as unsupported, and one
  that does not exist is an `ArgumentError`. `GlaPlus.Check.cover_witness/3`
  runs TLC to a state that makes an entry true. Ready-made entries:
  `GlaPlus.Laws.covers_partition/2`, `GlaPlus.Laws.covers_node_down/1`.
- Each run has a directory of its own (`_gla/runs/NAME.OSPID-N`, and
  `_gla/runs/NAME` a link to the latest), so two checks of one name at
  once do not overwrite or delete each other's model (step 113).
- The language: pattern matching, maps, binaries, closures with
  effects, recursion with effects, `try` around effects, the
  `Enumerable` protocol and streams with effects.
- The runtime: GenServer, gen_statem, `receive`, links, exit signals,
  monitors, aliases, timers, an optional clock (`clock: :quiet` or
  `true`), names, the process dictionary, ETS (shared between processes
  with `shared_ets: true`), `persistent_term`, `counters`, `atomics`;
  `supervisor`, `DynamicSupervisor`, `Task`, `sys` and more from their
  own source; models of `Registry`, `:pg` and `:global`.
- Two and three nodes (`nodes:`, `links:`, `auto_connect:`):
  `Node.connect/1` and `Node.disconnect/1`, messages on their way
  between nodes, monitors and links across nodes, `GenServer.call`
  and `GenServer.cast` to a server on another node (step 117: the
  request on its way, the server's step and the reply on its way are
  three steps, so a caller can be told `nodedown` for a request the
  server has handled; step 119: a name of another node, `{name, node}`,
  is looked up by that node when the message, the monitor or the
  request arrives; step 120: a monitor of a pid of another node whose
  process is gone says `noproc` when that node's answer is back, and
  `noconnection` when the link goes before),
  `:net_kernel.monitor_nodes/1`, `Node.monitor/2`, `:pg` across nodes,
  `:global` on two nodes, and nodes that stop and start again
  (`restart:`, `GlaPlus.Node`).
- The same client code on real `:peer` nodes, to compare with what
  the model says (`GlaPlus.TwoNodes`, `GlaPlus.ThreeNodes`).
- Stubs (`stubs:`) for functions the model cannot run, including
  private functions; `GlaPlus.Model.choose/1` for choices the checker
  explores; `timer_budgets`; `floats: :fractions`.
- Random search (`search: {:random, runs:, depth:, seed:}`, TLC's
  simulation mode): a run ends where only the stutter is left, and
  each step works out the successors of one process or one kind of
  step of the system instead of all (step 114: 2 to 2.7 times faster
  runs, over the same steps).
- `mix gla.check --replay` writes, for a counterexample of a
  single-node scenario without stubs, a script that runs the same
  schedule on the BEAM.
- Guides: getting started, scenarios and properties, distributed
  scenarios, stubs, what a result means; examples under `examples/`.

### Experimental options

- `node_steps: :together` (with `nodes:`): steps of one node that no
  other node can observe are taken together. Off by default. Its
  soundness rests on a written argument and on tests, not on a proof;
  it falls back to the steps apart when a run reaches `:global`, a link
  between two nodes, a node that stops, a call to another node or a
  signal to a name of another node (`{name, node}`). With it a sleep
  begins before all other steps even beside an idle server of the node
  (what its step read is looked at again; the check falls back if it
  would have differed). Steps 105 and 110.
- The models of two and three nodes are younger than the single-node
  model and have run through fewer programs.

### Known limits

- More than three nodes; `:global` on three nodes, with
  `auto_connect: false`, or after a node has stopped; `GenServer.multi_call`;
  `Process.exit/2` across nodes; `:erpc`,
  `:rpc`, `Node.spawn`; a distributed `Registry`.
- Replay is not for scenarios with stubs. On several nodes it is also not
  for timers, a `gen_statem`, a node that stops, `:global` and `:pg`.
- Floats only as exact fractions; bitstrings that do not end at a whole
  byte; hashes such as `erlang:md5/1`; I/O; the wall clock
  (`System.system_time`, `DateTime.utc_now`) without a stub;
  `System.monotonic_time` without `clock:`.
- `:telemetry` and other libraries that are not translated stop the
  check as unsupported until they are stubbed; Logger calls are
  skipped.
- A large callback module can produce a generated module that TLC
  needs minutes and gigabytes for; some searches in the notes did not
  end.
- The test suite of the repository runs TLC and takes hours; the slow
  tests run apart, in named groups (`scripts/slow.sh`).
