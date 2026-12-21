# Changelog

## Unreleased

- Replay of `:global` names, including competing registrations on
  reconnect and partition reports with `connect_all: true` on three nodes.
- Added `GlaPlus.Laws.requests_accounted_for/2` and
  `GlaPlus.Laws.quiescent_mailboxes/1` for finished runs.
- Reuse the selected segment in `node_steps: :together` while keeping
  every intermediate state in the trace.
- Checked GenStage 1.3.2 manual demand, cancellation and resubscription
  with buffered events across two nodes.

- Distributed replay now follows a remote stop after a disconnect with
  `auto_connect: false`, even when OTP has already consumed the monitor
  notifications.

- Fixed (step 155): a `:global` registration can run before a new
  connection exchanges names or before a name server handles a cut.
  This exposes missed conflicts, deadlocks in `:global.sync/0` and a
  case where both Highlanders keep their children after reconnecting.
  A pending lock request can advance even when a timer budget is spent.
  Distributed replay of timer stubs on Elixir 1.19 works again.

- Fixed (step 155): the model now follows OTP more closely in four
  places. The worker of an `:erpc` call, multicall or send_request ends
  with `exit({Ref, return | throw | exit | error, ...})` as
  `erpc:execute_call/4` does, so a process linked to it ends with it and
  a monitor reads that reason; a cast's worker ends normally, a call to
  the caller's own node without a timeout runs in the caller, and an
  invalid module, function or argument list raises `{:erpc, :badarg}` in
  the caller. `GenServer.multi_call` and `:erpc.multicall` monitor with
  a tag, so what a timed-out multi_call leaves in the mailbox is the
  tagged message and not a `:DOWN`; `monitor/3` with `tag:` is modelled.
  `GenServer.stop/3` follows the running release: a server that ends
  with the stop's reason before answering is a successful stop from OTP
  28 on and an exit on OTP 27, and past the shared deadline
  `proc_lib:stop/3` raises `:timeout_value`, as OTP 27 to 29 do. A late
  acknowledgement of a stop, a late answer of `:sys.get_state` and a
  late `GenServer.reply` to an alias on another node are sent whether or
  not the alias is still open, so they reconnect the nodes. A start that
  times out or fails removes the caller's link as `proc_lib:sync_start`
  does, including a link the child unlinked and re-made in `init/1`
  under `async_signals`. Three things now stop the check as unsupported:
  `:erlang.exit_signal/2` of a GenServer or gen_statem to itself (what
  Elixir 1.21 compiles `Process.exit(self(), reason)` to), `monitor/3`
  options other than `alias:` and `tag:`, and Registry registration by a
  process that itself linked or unlinked the partition under
  `async_signals`.

- Changed (step 155): replay on real nodes follows more of what real
  nodes do and refuses the rest when the script is written. A lock
  request that is on a connection ahead of another packet reaches its
  lock server with it; a scope of `:pg` is suspended before a step that
  ends a connection, so that a read after the cut still finds the
  members the model has; a message to a process of an earlier start of a
  node is passed on and dropped by the node; the clients of a restart
  get their `registered:` names; tagged monitor messages are compared as
  they are; a process linked to the worker of an `:erpc` call ends with
  the worker. No script is written for `connect_all: true`, for a stub
  outside the scenario's modules, for a lock that the trace still
  refuses after the holder's connection has ended, for a read of a scope
  after a join or leave of its own node has made it handle a held
  update, for an order of lock requests that one connection cannot have,
  for a timer of OTP's own code that fires (the time limit of a stop, a
  start or a multi_call), or for a `:sys` request; the messages say in
  plain words what is not replayed. Stubs apply in the scenario's
  modules and in the script's copy of `supervisor`, as in the model. The
  relay decodes `:pg` payloads safely and closes the listeners of a node
  that stops.

- Regex: a positive lookahead that can come before the first character
  of a match (`((?=a))a`, `(?:(?=a))a`, `((?=a)|(?=a))a`, `(?=a)a?a`, at
  any depth, but not `(?=a)a`) is unsupported on OTP 27, and on later
  versions with caseless, because PCRE's search optimization can skip a
  valid match. A capturing group inside a lookaround under a repetition
  is unsupported on OTP 27, where PCRE keeps what a failed iteration
  captured. (Before, one shape of the first kind was refused and its
  siblings were answered wrongly.)

- Laws: `fenced_in_order/1` (accepted tokens never decrease per
  resource, without trusting a recorded fence); `linearizable/3` takes
  pending operations, `{start, :pending, request}`; the docs of the
  history laws say what each cannot see.

- Regex checks skip impossible nonempty retries and reject POSIX
  collating elements and equivalence classes. On OTP 27, a group that
  refers to itself keeps its first successful match.

- Distributed checks and replay support `Node.list/1` for current nodes
  and `:net_kernel.monitor_nodes/2` with a `node_type` keyword, as used
  by Horde's node listener.

- TLC uses constant tables for atom order and conversion, updates maps
  with function overrides and checks for pending exits once per process
  across its ordinary actions.

- Distributed replay can delay the local decision in a multi-site
  `:global` lock request and reproduce reads before a `:pg` scope
  learns about a peer's members.

- With `async_signals: true`, a local peer can observe a link or unlink
  after the caller has moved on. A process exiting with `:noconnection`
  keeps its place in signal order during checking and distributed replay.

- Distributed replay follows `:global` lock requests and replies, including
  transaction callbacks, rollback and lost connections. It checks `:pg`
  membership updates and reads against real scopes.

- Large Elixir properties can start checking sooner. TLC skips repeated
  walks through their compiled functions during startup.

- `GlaPlus.Laws.no_resurrection/2` and `monotonic_reads/1` check for
  withdrawn versions that return and clients that read older data.
  `repair_equivalent?/2` compares the observed outcomes of two exhaustive
  recovery checks.

- A `:global` lock request can be outstanding on several nodes at
  once. A disconnect can lose one reply while another is already in.

- Three-node checks support `:global` locks and transactions. Names
  stay local by default. Set `connect_all: true` for shared registrations
  and overlapping partition prevention. The checker explores the extra
  disconnects and resolves name conflicts as groups reconnect.

- Distributed checks can run `:erpc` calls, casts, multicalls and
  individual asynchronous requests. A timed-out call can still have
  effects on its destination. `GenServer.multi_call` sends to all
  requested nodes and collects replies under one timeout.

- Distributed replay follows `:erpc` requests to their workers and
  `GenServer.multi_call` requests to each server, including missing
  names and lost connections.

- Distributed replay runs remote stop requests and follows the supervisor
  through child shutdown, including calls made in `terminate/2`.

- A caller can stop a remote server or supervision tree by pid or
  registered name. The model distinguishes the system reply from the
  server's exit, including a link lost between them. With a clock,
  `GenServer.stop/3` now shares one timeout across both waits on local
  and remote calls.

- `GlaPlus.Laws.linearizable/3` checks up to four completed operations
  against a sequential reference, preserving the order of calls that
  did not overlap.

- `GlaPlus.Laws.clean_handoff/3` checks that every accepted request
  was completed or handed to a successor exactly once at shutdown.

- Distributed replay applies clock and timer stubs to direct calls in
  the scenario modules. The script prints the replacements it uses.

- Distributed replay can stop a peer and start it again under the same
  name with the clients of each successive `restart:` entry.

- Three laws for writes. `GlaPlus.Laws.at_most_once_per_request/2` matches
  effects to request ids, so two effects of one request can no longer hide
  behind another request with no effect. `acknowledged_writes_survive/2`
  checks which writes a server has kept after recovery. `fenced_writes/1`
  checks each writer's token against the fence when its write was accepted.

- Security: the nodes that GlaPlus.TwoNodes, GlaPlus.ThreeNodes and the
  real-node tests start no longer have their cookie on the command line,
  where other users of the machine could read it with ps. The cookie is
  drawn at random once for the calling VM and given to each node, one
  that is started again too, over its standard input; the nodes listen
  on 127.0.0.1 only, and an epmd that such a node starts does too (one
  that already runs is left as it is, and by default listens on every
  interface; it tells node names and ports, not cookies). Until its
  cookie is set, a node has the default cookie of the user's
  ~/.erlang.cookie. This also repairs the harness on OTP 27, where the
  previous change called :persistent_term.put_new/2, which exists only
  from OTP 28.4. The standalone reproductions under docs/upstream_repro
  that start nodes (group, highlander, oban) used fixed cookies that are
  in the repository and listened on every interface; they now draw a
  cookie for the run, set it the same way and listen on 127.0.0.1 only.
- Fixed (step 131): two findings of a review of the kernel. (1) With
  `node_steps: :together`, a step that goes before all others must not
  be able to repeat for ever, and two such steps could: a send to a pid
  of another node whose process is gone (no message is made), and under
  `clock: :quiet` a sleep of no time. A process that did either for ever
  went first for ever, a message on its way to another process never
  arrived, and a check passed exhaustively (24 states) where the steps
  apart find the crash that message leads to (58 states). Both steps are
  now counted like the other steps that can come back to a state, so
  after 16 in a row one state is taken with all its steps; the argument
  for why a row of first steps ends is written out in GlaKernel.tla at
  GlaFarSteps. The cost was nil on the ten scenarios of step 127 that
  were compared and 2 states in 25 340 over 100 checks of the two- and
  three-node tests, with the same verdicts and ends apart and together.
  What remains: a process that sends to another node for ever goes first
  until the mailbox bound, and the check is inconclusive where the steps
  apart may show another process's crash first; it is never a pass. (2)
  The reply of `{:stop, reason, reply, state}` to a caller on another
  node was lost when `terminate/2` raised in a call of the kernel (a
  send to a name nobody has, a call to a server that is gone).
  gen_server sends that reply however `terminate/2` ends, unless the
  process is killed there, and so does the model now; two real nodes on
  OTP 28 show the same six outcomes. Tests:
  test/step131_kernel_review_test.exs, each fix with a copy of the
  kernel as it was, on which the wrong answer comes back.
- Changed (step 131): a review of the replay on real nodes (step 130). A
  counterexample now says which property it is of (`violated` in the
  result: kind, index, module, function and arguments of an Elixir law,
  the name of a check or invariant), and the replay script calls that
  law, not the first one with the same function name. For an invariant
  written in Elixir the model prints whether the run has ended in the
  violating state, and the replay gives the law that `finished` instead
  of reading it from the text of the reason. The script's last line now
  says how much a run has shown: REPRODUCED only where the property
  itself was asked of the nodes (an Elixir law, Deadlock, NoCrash);
  OUTCOME MATCHED where the steps and the end were the model's but the
  property is one the script does not ask (checks by name, TLA+
  invariants and properties, and one_outcome, which needs two runs); a
  TRACE MATCHED line comes before either. Exit status stays 0 for both,
  1 for NOT REPRODUCED, 3 for COULD NOT REPLAY. With `modules:` a trace
  step in code that the script does not instrument (Task, gen, a
  dependency that is not named) is now refused when the script is
  written, as it already was without `modules:`. The guide "Distributed
  scenarios" has a table of what a successful replay shows for each kind
  of property.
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
