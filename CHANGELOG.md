# Changelog

## Unreleased

- A call of a library function that its module does not export
  (`Enum.drop_list/2`, `:lists.sum/2`) is the error `:undef`, as on the BEAM.
  Written out, by `apply`, as a capture or with a computed name. It ran
  the private function before. An `UndefinedFunctionError` that is rescued
  has the module, the function and the arity, for the scenario's modules too.
- A stub of a function that the library calls inside another one takes
  effect: with `:lists.sort/1` stubbed, `Enum.sort/1` uses the stub. What the
  model cannot translate then stops the check. A part of the model itself
  (`GenServer.call/3`, `:erpc`) does not use such a stub, and the result says so.
- A stub applies to callbacks, to the first function of a client and to a
  call whose module or function is a value.
- The assumptions of a result name the stubs that replace nothing. The text of
  a result has a line for each such stub and for each stub that a part of the
  model does not use.
- A library module given in `ebin:` or `files:` runs in place of the operators
  for the installed one, also where the library calls it, and a reader of a
  `:pg` group that reaches one gets every order. Another `GenServer`,
  `Registry`, `:pg` or `:global` is refused.
- `mix gla.diff` can compare client returns and exits on two or three
  nodes. Return a list of notifications to compare their receive order.
- A process can use 72 more names, including `cs`, `item`, `job`, `group`,
  `first` and `state`.
- Stack overflows show the pending calls at the point of overflow,
  including frames pushed together in the last step.
- Scenarios with stubs preserve the order of `:pg.get_members` results.
  A stub inside a library call can inspect the first member even when
  the original function ignores order.
- A membership check such as `x in list` no longer pulls the task
  supervisor into an ordinary translation through `Enum`'s fallback.
- `Laws.bounded_concurrency/2` checks the number of active operations
  against a shared limit. `Laws.waiters_released/2` checks that each
  queued attempt in a finished run has one outcome, in any order.
  No activity under a positive limit or no waiters for the release law
  gives `NOT COVERED` with a reason that begins with `vacuous:`.
  A limit of zero explicitly requires no activity. Use
  `bounded_concurrency` in `invariants:`. It is refused in `finally:`
  and `cover_finally:`.
- `Laws.membership_consistent/4`: what a watcher was told of a membership (a
  snapshot and the joins and leaves after it) is the membership once all is
  settled, nobody is told as joined twice, and nobody as left that was not in.
  For `:pg.monitor/2`, a registry or a pub/sub of your own. The reason names the
  first notification that does not fit. `Laws.covers_membership/4` for `cover:`.
- A counterexample found with `async_signals: :all` on one node has a replay. The
  script keeps a message until the step in which it arrives, or takes the step
  that sends a signal later, and compares every step. A trace whose order it cannot
  force is refused with the step and the reason; so is every trace of
  a scenario with `nodes:` and `async_signals: :all`.
  Replays that had to keep a message end with `REPRODUCED WITH DELAYED
  MESSAGES` (or `OUTCOME MATCHED WITH DELAYED MESSAGES`), status 0. The signal
  order that Erlang guarantees allows such a delay. A current OTP may show it
  rarely or never on one node. Plain `REPRODUCED` is for runs in which nothing
  was kept.
- `Laws.membership_consistent/4` with nothing to compare in any run is `NOT
  COVERED` and no pass. The reason says whether the snapshot, the membership,
  `when:` or the link between the nodes was missing.
- `states` of a result is there for every counterexample found with
  `async_signals: :all`, also without `nodes:`.
- `:pg`: joins and leaves that come between the two messages with which two
  scopes meet are modelled. A check passed, "exhaustive", a program that takes
  for granted that the first join it is told of names the first member. On OTP 27
  and 28 a monitor is never told of a member that was there before, and a leave
  at that moment ends the other scope with `badkey` (reported as a crash). OTP 29
  tells of the later member first, or of a leave without a join, and can keep a
  group that has no members. Checks in which a scope starts while that of
  another node runs have up to about twice the states, and can have more ends.
- `:pg.monitor/2` and `:pg.monitor_scope/1`: an update from another node that
  takes several members out of watched groups no longer stops the check.
- The replay of a trace says that it cannot hold a scope of `:pg` between those
  two messages.
- `:pg`: a check on OTP 27 and 28 explores the orders of a group's members only
  from the moment the program can tell them. A program that uses `get_members`
  for nothing but the number of members, `in`, a sort, a `MapSet` or a
  comparison with `[]` or `[pid]` no longer pays up to n! for n members. Others
  pay from the read on; groups with a monitor as before. The ends of the runs
  are the same.

## 0.1.0-beta.4

- `own`, `owned`, `held`, `made`, `now`, `depth`, `back`, `at`, `of`, `gifts`,
  `heads`, `needed`, `erases` and `expr` are names a process can have. The
  model's TLA+ had taken them.
- `:pg` members that come from another node no longer always have the order of
  their joins. On OTP 27 and 28 a scope tells a new peer its members in the
  order of their pids, so a check there explores every order of the members
  that one node has in a group (also in the snapshots of monitors). A check
  could pass, "exhaustive", on an order that real nodes do not have. OTP 29
  keeps the order of the joins, and so does a check on it. This costs up to
  n! for n members. `pg_order: :by_start` assumes one order, that of pids
  whose numbers have not been used again, and lists it as an assumption.
- `:pg.monitor/2` and `:pg.monitor_scope/1`: joins from another node are told in
  one message for each group, and a join that is taken back is not told, if
  they come before the two scopes have met. On every OTP a check had one
  message for each. An update with several joins no longer stops the check;
  one that takes several members out of watched groups does.
- A connection that ends while a custom resolver of a `:global` name conflict
  runs is modelled (three nodes): the exchange that lost its connection cancels
  its resolver, a resolver on a third node may finish what it does, and a lost
  rpc alone keeps the other registration. Such a program stopped the check
  before. The request of the rpc is no message of its own, and the answer of a
  resolver is dropped once either end gives up the exchange.
- `ets_select: :continuation` leaves out the runs in which a full batch of
  `:ets.select/3` over a hash table ends the table at once; a result with it is
  not exhaustive. The default explores both.

- Two lookups of a name are two steps however the code is reached: through
  `&Mod.fun/1` and `&Process.whereis/1` given to `Task`, `Agent`, `Stream` or
  `Enum`, closures in terms, in the process dictionary, in tables, returned by
  functions, called by recursive functions. Such code could run as one step, and
  a check could pass, "exhaustive", without a race that the BEAM has. A lookup
  that still has to share a step makes the result not exhaustive. Captures in
  constant maps, recursive functions that capture themselves and
  `Task.async_stream` with a capture are translated.
- `Process.info(self(), :links)` is a step of its own.
- A private function is not found from outside its module: a remote call,
  `apply/3`, `&Mod.fun/1` and `spawn/3` give `:undef`, and a private callback
  (`handle_continue/2`, `terminate/2`, ...) is no callback. They ran before.
  The check also follows a private `init/1`, a call through `apply/3` with
  a computed argument list and a private function given to `Task` or `Agent`
  by module and name. The process making the remote call raises `:undef`,
  including when Elixir removed the unused function from the compiled code.
- `Function.capture/3` and `&mod.fun/1` with the module in a variable give the
  function. Before, they gave a tuple that was no function.
- The name of an Erlang named fun (`fun G(N) -> G(N - 1) end`) is the fun, not
  the function of the module with that name.
- `<<rest::binary-unit(16)>>` matches, and builds from, a multiple of the unit
  only. `function_exported?/3` raises for arguments of the wrong type.
- A call, stop, `:sys.terminate/2,3` or `GenServer.whereis/1` with a term that
  names no server (`{:ok, pid}`, `"x"`, `{pid, node()}`) raises as on the BEAM.
  It was `:noproc` or `nil`, and a check could pass on that. For the stops,
  `:sys.terminate`, `GenServer.whereis/1` and `Process.send/3` with
  `:noconnect`, a node that is not in `nodes:` is one that cannot be reached,
  as it was for calls; so is `:nonode@nohost` when the scenario has nodes.
- A call can be answered by a plain `send(pid, {tag, reply})`, also from a
  process that received the `:"$gen_call"` message itself, or through the alias
  in the tag. The check reported a deadlock before.
- `GenServer.reply/2` and its OTP equivalents now leave `NoWaitCycle`
  enabled. The check follows delegated replies, including those sent
  after `{:noreply, state}`. It still reports a cycle when a helper holds
  the tag but has no way to answer. A bare reference cannot answer a
  call waiting for the full `[:alias | ref]` tag.
- `NoWaitCycle` no longer reports a cycle too early when a helper gets the
  reply tag back only in an exit reason: of a failed `start`, of a server that
  died in a call, or over a link.
- Creating a named ETS table, finding its name taken and deleting it are steps
  without `shared_ets` too, also for private tables. Before, a check could miss
  that another process claims the name in between.
- A comparison with an integer literal outside TLC's range (`T =< 4294967295`)
  works. `:gen_server.receive_response/2`, `:timer` and `:erpc` have such
  guards. Arithmetic with one still stops the check.
- `GenServer.reply/2` to a `from` that has no pid in front returns `:ok`, as
  OTP's does. A gen_statem's `{:reply, from, reply}` action with such a `from`
  ends the machine. Both stopped the check or raised before.
- A request of `:gen_server.send_request/2` ends with its answer,
  `demonitor` or the server's end: a later reply is dropped.
  `receive_response/2` leaves the program's own `{ref, :ok}` messages alone.
- `:sys.terminate/3` gives up after its timeout on one node too, and a process
  that stops itself gets `:calling_self`; it waited for ever.
- `Process.demonitor(ref, [:info])` of a monitor of `{name, node}` is `false`
  while there is no connection to that node. A reference that another node made
  is a `:badarg` for `demonitor`, and no timer for `read_timer` and
  `cancel_timer`.
- `:"$none"` is an ordinary atom as a name, a state and a result.
- A timer that is due fires, and `:pg` and `Registry` hear of a death, while
  messages and signals are on their way. They waited until nothing was, so
  `eventually:` and `leads_to:` had false counterexamples beside two nodes that
  never stop talking, and runs in which a timer comes before a message of another
  node or a `DOWN` were missing: with `nodes:`, `async_signals:` or `clock: true` a
  check can have more states now, and find more. With `clock: :quiet` a
  counterexample of a run in which no time passes says so.
- `checks: [:no_unexpected_messages]` missed a message if another run led to the
  same state without it. So did an invariant of `props:` that reads `last`.
- `Laws.no_orphan_workers/3` and `Laws.covers_workers/2`: an owner that is dead
  has no children. Its living workers passed, and one that stopped its workers in
  `terminate/2` was said to have dead children.
- `Laws.no_stale_routing/2`: an owner that has its key again is no old one.
- `Laws.resources_released/2` tells the message of a timer from an equal one, and
  finds a reference of the operation in the value of a reply and in what a
  function has kept.
- A property function named `no_orphan_workers` no longer raises
  `ArithmeticError`.
- The result of a scenario that stops a node lists that the link is gone at once
  as an assumption, with two nodes too.
- Names `{:via, module, name}` with a module of the scenario: its
  `whereis_name/1`, `register_name/2`, `unregister_name/1` and `send/2` are called
  as on the BEAM, by calls, casts, stops, `:sys`, `send_request/2`,
  `GenServer.whereis/1` and starts of `GenServer`, `:gen_server`, `:gen_statem`,
  `Agent` and supervisors. They stopped the check before. With a module that is
  not the scenario's, or lacks the function, the check still stops and names both.
- Editing a macro in `files:` recompiles later files in the same VM.
  Paths and atoms beyond Latin-1 now round-trip through TLC.
- `skip_generic:` can no longer disable the probes that detect unsupported
  operations, additional outcomes or timer limits. Results and manifests
  report cuts in a separate search for terminal observations.
- Shared ETS checks include denied accesses and private table deletion.
  OTP 28 and later can transfer a table to an heir without gift data.
  Corrected match variables, bound-key select continuations, regex capture
  validation and repetition counts containing tabs.
- `:pg.join/3` with a scope that is not there exits with the request that
  the running release sends: OTP 29 has another one than 27 and 28.
- Replay keeps the scheduling point when an operation raises and the
  caller handles the exception. Replay now indexes signals in flight.
- `mix gla.diff` reports incompatible startup order and timer budgets as
  incomplete. Deterministic probes report a difference when the BEAM
  returns and the model crashes or deadlocks.
- `:ets.update_counter/3,4` now rejects integers inside an update list.
  A scalar increment is still valid. Previously, a mixed list could change
  an existing row or insert the default where the BEAM raises `:badarg`.
- Direct `:erlang.spawn_opt` and `Process.spawn` calls with literal options
  reject malformed entries, unknown keys and invalid values such as
  `priority: :bad` in the caller. Repeating an
  identical literal monitor requests a single notification.
- Tests only: those that run real nodes or the BEAM compare with the model's
  outcomes, wait for conditions instead of fixed times, and do not depend on the
  case before (`test/support/real_runs.ex`, step 211 of `docs/STEP41.md`).
- `spawn_opt:` of a start (`GenServer`, `:gen_server`, `:gen_statem`, `Agent`,
  supervisors) is read option by option. One that the BEAM refuses
  (`[bogus: 1]`, `[priority: :bad]`, `[link: true]`) raises `ArgumentError` in
  the caller; before, the start succeeded and a check could pass wrongly. Those
  with an effect that the model lacks stop the check and are named:
  `max_heap_size` other than 0, `message_queue_data: :off_heap` without
  `async_signals: :all`, `:link` of a start without a link, `link: options`,
  `scheduler`.
- Of several `timeout:` or `spawn_opt:` options of a start the first counts, as
  on the BEAM. `[timeout: :infinity, timeout: 0]` was a start with the time 0
  and gave a false counterexample.
- `Process.send_after/4`, `:erlang.send_after/4` and `start_timer/4` raise for an
  option other than `abs: boolean`, and of several the last counts.
- A start with `name: :undefined` stops the check.
- A worker of `:erpc` or `:rpc` that had returned was reported as crashed
  (`NoCrash`) once its node stopped. It is not any more. A worker that still
  runs when its node stops is as before: the caller gets `:noconnection`. The
  replay of a `NoCrash` counterexample does not name such a worker among the
  crashes either.
- `app_env:` of a scenario is the application environment that
  `Application.get_env/2,3`, `fetch_env/2`, `fetch_env!/2` and
  `:application.get_env/2,3` read. They stopped the check before. A key that
  is not listed has its default, and the result says so in its assumptions.
- Start options that OTP passes over (`shutdown: 5`) no longer stop the check,
  and the message for `debug` and `hibernate_after` names the option. A `name:`
  among the options of `:gen_server.start_link/3,4` or
  `:gen_statem.start_link/3,4` is no name, as on the BEAM; the model gave it to
  the process.
- A child whose start is `{GenServer, :start_link, [Mod, arg]}` (or another
  start function of GenServer, `:gen_server`, `:gen_statem`), under a
  Supervisor or a DynamicSupervisor.
- `:erlang.phash2/1,2` of a term that is written out at the call. That of a term
  of the run still stops the check, with a message that says why.
- `:ets.whereis/1`: the reference of a named table, which the other ETS
  functions take, or `:undefined`. `:erlang.module_loaded/1`: `true` for the
  modules of the scenario and of the libraries the model has; for another
  module the check stops and names it.
- A name `{:via, module, name}` with a module other than `Registry` stops the
  check as unsupported and says which module, in a call, a cast, a stop,
  `GenServer.whereis/1` and a start. Before, the name was nobody's without a
  word: a call exited with `:noproc`, a cast was lost, `whereis/1` was `nil`,
  so a check could pass, or fail, wrongly. (`:sys.get_state` calls the module's
  function, as before.)
- `Laws.resources_released/2`: an operation that is over (returned, raised,
  timed out) left no monitor, alias, timer, link, process, ETS table, name or
  late message behind. The reason names the operation, what it left and the
  step that made it. `GlaPlus.Operation` marks an operation in the program;
  `Laws.covers_operation/1` is a cover for its end.
- `Laws.no_orphan_workers/3`: every living process that was started during the run
  is the child of an owner (a supervisor of OTP, or a server that keeps a record
  of what it starts), and no owner has a child that is dead. The reason names the
  processes and the steps in which they were started or ended.
  `Laws.covers_workers/2` is a cover for a child that ran.
- A property function that raises in a call within another one is reported with
  what it raised, not as calls deeper than `max_stack`.
- `Laws.cleanup_on_return/2` checks a kept client's monitors and timers
  or all workers started during a run. Use `Laws.resources_in_use/2`
  in `cover:` to require acquisition.
- `Laws.no_stale_routing/2`: a request that began after its key had changed
  hands does not go to the old owner, alive or dead. With it the view has the
  registered names and the ETS tables (`names`, `tables`).
- `Laws.answered/1` asks for the answer to each request. Before, a later
  answer to the same caller counted for a call that was cut off, and a call
  that timed out was not held to anything; such a check could pass. A call
  that timed out is not answered now, so a caller that catches the timeout
  and stays breaks the law. The reason names the request.
- `:gen_statem`: the timeouts that a callback asks for start after the state
  enter call that follows it, as in OTP. With a clock and an enter call that
  takes time they came too early before, so a check could pass wrongly.
- `:gen_statem`: a state enter call may return `repeat_state`; it is made
  again with the same old state. The reasons after `{:postpone, true}` and
  after a `next_event` with an unknown type in a state enter call are OTP's.
- A `$gen_call` message written by hand whose from is no `{pid, tag}` is a
  call for a gen_statem (`{:call, from}`; it was an `:info`) and for a
  GenServer (`handle_call/3`; the check stopped). A reply to it still stops
  the check, and so does the end of the server while it handles one.
- `eventually:` and `leads_to:` take less than half the time they took in
  scenarios with many states: which conditions of fairness a step meets is
  worked out once for each step. Checks in which a node of three loses another
  one while they exchange `:global` names have up to 12 % fewer states.
- `eventually:` and `leads_to:` cost less in scenarios with many states: from
  2,000 states on the check goes on with the states of a check without them,
  and in a second run of TLC finds the whole trace. The three-node `:pg`
  program that did not end in 15 minutes takes 4 minutes.
- `async_signals: :all`: messages between processes of one node are on their
  way too, and arrive in a step of their own. Only the order of one sender to
  one receiver is kept, as on the BEAM. `true` and `false` are as before; any
  other value is refused now. A counterexample found with it has no replay.
- The assumption about delivery in a result says which order of messages the
  check covers and which it does not.
- `mix gla.coverage SCENARIO.exs` lists the branches and clauses reached
  by a bounded exploration, with source locations. It runs separately
  from the property check. Pass several scenario paths to count each
  alternative once across their searches.
- `GlaPlus.TwoNodes.run/5` and `GlaPlus.ThreeNodes.run/3` take `where: true`
  (a run that is not finished says where each process without a result
  waits, as stack frames) and `limit_ms:`. When a live process has no
  visible frames, the harness reports `:unavailable`.
- A recursive function that passes a local capture to a loop can now
  send messages in that callback, as in Broadway's acknowledger.
- `mix gla.diff SCENARIO.exs` compares client returns sampled on a single
  BEAM node with the full set of client returns in the bounded model.
  Add `--exits` to compare client exit reasons or `--mailboxes` to compare
  the messages left after all clients return. `--resources` compares
  direct monitors, links and counts of owned ETS tables. Mailboxes and
  resources require a closed group of clients in `keep_alive`.
- `mix gla.diff --arguments TARGET` checks valid, boundary and invalid
  argument values against the BEAM. Use `--arguments list` to see the calls.
- `mix gla.diff --options TARGET` checks generated option lists against
  the BEAM, including duplicate keys and invalid elements. Use
  `--options list` for the supported APIs and `--case N` to rerun one case.
- `mix gla.profile SCENARIO.exs` breaks down one check by phase and
  shows each TLC run, including retries and observation searches.
  Set `GLA_PHASES` to an absolute file path during a suite run and use
  `mix gla.profile --suite FILE` to total the phases and count JVM launches.
- `scripts/matrix.sh --shard 1/2` and `--shard 2/2` split one test tier
  across two hosts. Run both shards on the same revision and version pair.
- `GlaPlus.Check.run_many/1` checks scenarios in order. With `GLA_SHARE_TLC=1`,
  consecutive compatible inputs and their follow-up searches can reuse
  TLC initialization. An incompatible input ends the current group.
  Each search has its own queue, fingerprints and trace.
- `GlaPlus.Laws.exclusive_execution/1` checks that concurrent operations
  use different keys, for example worker pids on loan from a pool.
- A counterexample of `eventually:` without an end is the same one in every
  run: TLC is given a fixed fingerprint function.
- `mix gla.check --cache` reuses TLC's output for an identical exhaustive
  pass (off by default; the scenario is still translated).
  `mix gla.bench SCENARIO.exs [--repeat N]` times repeated checks, and
  `mix gla.compare BEFORE.exs AFTER.exs` compares two results. It shows
  the first differing trace step or sorted observation. A failure to run
  the comparison after the task starts gives status 3.
- `mix gla.check --export-test PATH_test.exs` writes an ExUnit test for a
  counterexample. It requires the scenario to pass exhaustively.
- `mix gla.check --explain` suggests how to investigate incomplete
  searches, missing coverage and common bounds.
- Translation reads Core Erlang only for candidate callbacks and reuses
  it within the check. A new translation reads the current BEAM files.
- `mix gla.check --shorter` looks for a shorter violation of the same
  property beside a random counterexample. The original trace is kept, and
  the shorter one can have another cause.
- Diagnosis follows registered names, persistent terms, monitors and
  changes of connections. It follows a `Task.async` reply and the end of its
  worker to the owner's mailbox, and for a shared `:set` table it names the
  step that last changed the row a lookup reads.
- A name of a spare process in `expect_exit` that the code does not get to
  start is left out, so an unsupported operation before the start is
  reported as such.
- A vacuous result says that an exit missing from `expect_exit` can be the
  cause. The reason of a failed law with arguments shows the results and
  states of the view beside the arguments.
- On Elixir 1.19 and 1.20 the model of `Task.async_stream` asks for the
  monitor of a linked task after it has started the task, as Elixir does.
  With `async_signals: true` a check now finds `{:exit, :noproc}` in place
  of a task's own reason. A stream has more states there than before.
- `spawn_opt` and `Process.spawn` with `monitor: [tag: term]` are in the
  model, with `link` too, and `monitor: []` is `monitor`. Another monitor
  option stops the check with a message that names it.
- `eventually: [{Mod, :fun}]` checks that a predicate of the view is true at
  some state of every fair run, also of a run that never ends. A
  counterexample without an end has the step it goes back to in `loop`.
  Experimental, and for small scenarios: it costs two to three times the
  states and a search for cycles. See the guide "Scenarios and properties".
- `leads_to: [{{Mod, :p}, {Mod, :q}}]` checks that in every fair run a state
  with `p` is followed by one with `q`, or is one. A counterexample names the
  step in which `p` held. If `p` is true in no run the result is
  `:not_covered`. `GlaPlus.Laws.answered/1` gives such entries: every call
  that a server took is answered, or its caller is gone. Experimental, as
  `eventually:` is.
- `:maps.from_keys/2` is in the model. `spawn_opt` and `Process.spawn` with
  `[:monitor]`, and on OTP 29 with `[:link]`, take a function that has
  arguments, as the BEAM does; the check had a `badarg` in the caller.
- gen_statem: the timeout `update` in a state enter call is resolved together
  with the timeouts of the callback before it, and `{:postpone, false}` there
  also takes back the `:postpone` of a `repeat_state`. The reply of
  `{:stop_and_reply, ...}` reaches a caller on another node when the module
  has no `terminate/3`.
- With a clock, `:sys.get_state` starts the integer idle timeout of a GenServer
  again, as gen_server does.
- A cast to something that is no server, such as `{:ok, pid}`, raises
  `FunctionClauseError`; the check had `:ok`. A cast to a `:via` name of a
  `Registry` that is not there is `:ok`; the check raised `ArgumentError`.
- `demonitor` with `:flush` removes the first five-element tuple with the
  reference, whatever its tag is, and nothing while the monitor is active.
- A receive clause whose pattern has no translation (bits that do not fill a
  byte, a float in a binary) stops the check as unsupported when a message
  gets to it. It never matched, and the check could pass.
- `Process.send/3` and `:erlang.send/3` with `:noconnect` return `:noconnect`
  and send nothing when there is no link to the other node. The model made
  the link and delivered.
- `inspect/1` of a struct stops the check as unsupported; it printed a map.
- A task of `Task.async_stream` has the process that started it in
  `$ancestors`.
- An improper list can be in the arguments of a scenario's process.
- The JVM is always run with UTF-8. In an ASCII locale (`LC_ALL=C`) atoms
  outside ASCII were one atom, and a check could pass.
- The JVM ends when the process that called `Check.run/1` is killed or the VM
  ends. A caller that traps exits finds no `{:EXIT, _, :normal}` of the check
  in its mailbox.
- `mix gla.check` exits with 3 when a check could not be run (wrong options,
  a missing or invalid scenario, an exception). It was 1, the status of a
  counterexample.
- `--diagnose` finishes on `examples/cancel/event_after_cancel.exs`. Replay
  scripts with a long string compile. `GLA_TLA2TOOLS` and `GLA_JAVA` can be
  relative paths.
- Process names that the generated TLA+ uses itself (`pc`, `type`, `content`,
  `attempt`, ...) are refused; TLC stopped with "Multiply-defined symbol".
  Local variables in optional checks and diagnosis no longer take process
  names such as `period`, `times`, `ix` and `idx`.
- With shared ETS, a call through a module variable in a closure can
  yield between reads even if the same call appeared inside a `try`.
  The check could miss a write between those reads.
- On OTP 28 and later a zero count on a group with alternatives, such as
  `(|(?=b)){0}`, stops the check as unsupported. PCRE2 can use a skipped
  alternative to decide where to start searching.
- Large integer lookup tables such as the ones in `Base.encode64/1` are
  written once. Greedy repetitions of character classes scan the matching
  bytes before trying the rest of the pattern.
- The translation of functions that call each other takes time linear in
  their number, not exponential.
- With `shared_ets: true`, `:ets.info`, the creation of a named table and a
  use of a table that fails end a step like any other use. A race between
  such a check and the write after it was missed. Scenarios with them have
  more states. The size of another process's private table stops the check.
- ETS: a match specification that the BEAM refuses is a `badarg`, a call that
  fails inside the body of one is `:EXIT` where it stands, `:ets.select/1`
  sees what changed since the batch before (ordered_set) or stops the check
  when rows to come have changed (other types), `:ets.setopts/2` takes
  `{:protection, _}`, and `update_counter/4`, `update_element/3` and `info`
  fail as they do on the BEAM.
- `Process.get`, `put` and `delete` take a stored `:undefined` for no value;
  `:lists.foreach`, `foldl` and `map` with effects no longer take a map or a
  range; `String.replace` refuses a function of the wrong arity.
- Patterns with many `::utf8` segments no longer double the generated code
  with each. Sorting many keys and inserting into a large ordered_set are
  faster.
- What one death sends to one process comes in the BEAM's order: tables for
  an heir in the order in which the owner got them, `DOWN` messages of
  several monitors on one node in the order of the monitors (tagged ones,
  and with `async_signals`). Traces and numbers of states can differ.
- With `async_signals`, a process that ends gives up its tables before
  others can tell that it is dead (with `shared_ets`, or a named table).
- `{:nodeup, node}` arrives before anything that node sends over the new
  connection.
- `Process.info(pid, :registered_name)` is a step of its own.
- `node_steps: :together` does the check again without the sends that go
  first when a monitor finds nobody under a name of another node; it could
  miss the run in which the `:noproc` is first.
- `{name, node}` with a node that is not in `nodes:` gives what an
  unreachable node gives (`{:nodedown, node}`, `:noconnection`, a send that
  is lost), and each node has its own group leader at the start.
- The assumptions of a result name three runs that are not explored: a timer
  before a signal that is on its way, two ends of a cut that notice it at
  different moments (three nodes), and a table that is gone while its owner
  still has its name.
- Tests: two joins of one `:pg` update from another node are held in each of the
  two orders real nodes give (step 167); one run with the other order failed it.

## 0.1.0-beta.3

- A feature that the model's own library code does not have is named in the
  result (`spawn_opt with options other than link and monitor`); some were
  reported as a call to `:erlang.nif_error/1`. `expect_exit` with a name
  that no process of the scenario has is an `ArgumentError`; TLC used to
  stop with an unknown operator.
- `mix gla.check --diagnose` explains a counterexample: the recorded
  predecessors of the last step, a mark on each step whose origin the
  graph cannot account for, and, for a lost update on one server, a
  TLC-confirmed comparison with a passing order of the same calls.
  `--diagnose-html` writes the same as a page. The guide "What a result
  means" says what the slice and the comparison leave out.
- `mix gla.replay REPLAY.exs [--timeout SECONDS]` runs a replay script
  and exits with 0 only when the script printed a final verdict line: 1
  not reproduced, 2 no verdict, 3 could not replay, 4 for a failed start
  or a status that does not match the output, 124 at the deadline.
- `:erpc`: a request whose caller has given up (a timeout, or a
  collection that was abandoned) is modelled, and a real crash in it is
  still found. Absolute deadlines (`{:abs, time}`) stop the check as
  unsupported. A replay refuses a trace in which a deadline is decided
  by the clock.
- `TIER=smoke scripts/check.sh`: ten tests in about half a minute, for
  work in progress.
- Differential tests (full tier, and `scripts/fuzz.sh --diff SEED`):
  generated expressions and small racing OTP programs run on BEAM and
  in the model, and the ends are compared in both directions.
- Seven examples of laws on programs that go wrong only in some
  interleavings, each with its repair: `examples/late_reply`,
  `stale_answer`, `shared_demand`, `cancel`, `replica`, `transfer` and
  `shutdown`. See "Examples that race" in the guide "Scenarios and
  properties".
- The generated Registry programs compare the order of `Registry.keys/2`,
  with a control that finds it reversed.
- `Registry.lookup/2` and `dispatch/3` of a key that several processes
  have stop the check in a `:duplicate` registry with `partitions:` above
  1. The model gave the order of registration; the real order depends on
  the partition of each pid, so a check could pass wrongly.
- The guides say what a replay verdict shows and what the script does not
  observe. On one node `REPRODUCED` is about the scenario's `replay:` entry
  only.
- The replay script for one node compiles when the argument of a server
  names one that is listed later, or two name each other. All processes
  exist before the first turn and `init/1` runs in its process's first
  turn, as in the model. `{:pid, name}` in the values of `replay:` is
  the pid of that process, on one node and on several.
- A trace says "the call times out" or "the start times out" where it
  said "callee is dead" for a server that was alive, and "the call exits
  with" where the caller catches the exit.
- `:global`: a check could pass wrongly when a connection is cut while
  the name servers exchange names over it. A name server that has the
  exchanged names in its mailbox still applies them after the cut, so a
  name that was unregistered in between comes back, and a process that
  has taken it since can be killed. The model now has both cases, and the
  replay script forces the late one. Checks with global names and cuts
  have more states.
- `:global`: after a cut while the name servers exchange names, the model
  connected the two nodes again too early, before either name server had
  handled the end of the connection, and let one of them exchange names with
  a third node that it still waits for. Real nodes do neither, so a
  counterexample could have such a step. The replay script for such a cut
  now decides which node connects again, and no longer ends with
  `COULD NOT REPLAY` by chance.
- `:global`: the default resolver's kill now comes from the node on which
  the resolver runs. A check could report a loser that acts after the other
  node had the result, and could pass wrongly where a cut loses the kill, so
  that both processes live. After a cut, two nodes no longer connect again
  before a name server is done once a conflict was decided, for a third
  node, or after a second cut.
- `:global` on three nodes: a check could pass wrongly in three more cases,
  and now finds them. After a cut while a node joins, the process that locks
  for a name server can wait for ever with the lock, so
  `:global.register_name/2` or `:global.sync/0` does not return on connected
  nodes (`Deadlock`); no global name is needed for that. A node that joins two
  others at once can forget the names, and the locks, of the processes of one
  of them for good, with nothing cut. And a node that another one asks to
  disconnect still applies the names that this one sends right after.
  Neither of the first two gets a replay script; the replay task names the
  step.
- Three nodes with `connect_all: true` and no use of `:global`: after a cut
  while a node joins, real nodes can connect again because of a message that
  the check leaves out. The result now says so among its assumptions.
- `:global` with cuts: up to a third fewer states in an exhaustive check,
  with the same verdicts and ends.
- Comparing a proper list with an improper list that begins with it, as
  in `[] < [:a | :b]`, ended only at the time limit. It now gives the
  order of the BEAM.

## 0.1.0-beta.2

### Security

Update your checkout before starting test peers on a shared network. The
peer harness in the repository before this tag used a fixed cookie and listened on all interfaces.
Anyone able to reach a running peer and use that cookie could execute
code on it.

The harness now binds distribution to 127.0.0.1 and supplies a random
cookie over standard input, including at restart. The cookie is shared
within the calling VM and stays off the command line. Before it is set,
a peer uses the user's default cookie. A newly started epmd binds to
loopback too. An existing epmd keeps its own settings. The standalone
Group, Highlander and Oban reproductions also use private cookies and
loopback. The harness works on OTP 27 again.

### Corrections after review

- A server started under `{:global, name}` registers on one node after
  the other, as `:global.register_name/2` does. It was one step, and a
  check could pass that real nodes fail.
- Everything sent before a disconnect that a name server asks for
  arrives, of every kind and in order. An exit signal was dropped.
- A cut during a registration or an exchange of names is mended when
  the lock is deleted. A registration without its lock takes the old
  name away.
- A result says when the ends of the runs are not known:
  `terminals: nil` with `terminals_reason`. It was an empty list.
- With the experimental `node_steps: :together`, a process that made
  references, unique integers or timers for ever could hide a crash
  behind an inconclusive end. A reduced search that stops at any limit
  is done again with the steps apart.
- A replay script follows the `:global` name servers step by step. It
  could say REPRODUCED although they had taken another order. A timer
  under one second with steps before it fires is refused when the
  script is written. A script killed after its first line ends with
  143; status 0 is a result only with a verdict in the last line.
- `:gen_server.abcast`, `Node.spawn` and `:erpc.cast` follow OTP on
  arguments of the wrong kind.
- A program's own lock on the resource `:global` is unsupported.

### Speed and tests

- A small check takes 2 to 4 s instead of 6 to 16 s.
- `mix test` runs a fast tier. `scripts/matrix.sh` runs the full tier
  on Elixir 1.19 with OTP 27, 1.20 with OTP 28 and 1.21 with OTP 29.

### Distributed checks and replay

- Run `mix gla.check FILE --replay` to replay a distributed counterexample
  on real peers. Replay follows connection changes, node stops and
  restarts, registered restart clients, remote server stops, supervisor
  shutdown, `:erpc` request collections, selected `:rpc` calls,
  `GenServer.multi_call`, `abcast`, `:pg` membership, `:global`
  locks and names, custom name resolvers, both `:gen_statem` callback
  modes and supported clock and timer stubs. Replay also follows real
  `start_timer/3` timeouts to self up to two seconds.
- Use `connect_all: true` for shared names on three initially connected
  nodes. The checker explores overlapping partition prevention, conflict
  resolution and concurrent lock requests. Replay orders partition
  reports and checks owners while OTP schedules internal name writes.
- Replay selects the exact violated property and carries the model's
  `finished` flag. `REPRODUCED` means the script checked an Elixir law,
  crash or deadlock. `OUTCOME MATCHED` means the observed outcome agreed
  but the script did not check the property. Both exit with status 0.
  `NOT REPRODUCED` exits with 1 and `COULD NOT REPLAY` with 3.
- Check remote `GenServer.stop/3`, graceful supervisor shutdown,
  `GenServer.multi_call` and `:erpc` calls, casts and multicalls.
  Track asynchronous requests individually or in labelled collections.
  Check `GenServer.abcast`, selected
  `:rpc` calls, unlinked `Node.spawn` on stable connections and `:pg`
  scope and group monitors. Current-node lists and node monitors support
  node type selection. `GlaPlus.TwoNodes.run/5` accepts `auto_connect: false`.

### Correctness and compatibility

- When a reduced search reaches the mailbox bound, retry once with
  `node_steps: :apart` to look for an earlier counterexample.
- On OTP 27 refuse a positive lookahead followed by a multiline `^`
  before the first literal. PCRE 8 can skip a match at that position.
- Separate cached upstream source builds by Elixir and OTP version.
  This prevents older VMs from loading incompatible BEAM files.

**Rerun earlier passing distributed scenarios.** The checker now explores
several schedules that the code before this tag missed.

- Fixed false exhaustive passes with experimental `node_steps: :together`
  when a loop sends to a dead remote pid or sleeps for zero time under
  the quiet clock. The checker periodically considers every enabled step
  when a preferred step can repeat.
- A registration can precede name exchange or disconnect cleanup.
  A pending lock request can advance after the timer budget is spent.
- Cross-node messages, monitors, links, unlinks, exits and death notices
  can be in flight separately. A disconnect can replace a pending death
  reason with `:noconnection`. Signals preserve sender order where OTP
  guarantees it. Local links and unlinks can also be delayed under
  `async_signals: true`. Nodes can halt with that option enabled.
- A server stop uses one deadline for the reply and the exit. The stop result
  when the server dies first follows the installed OTP release. Late
  alias replies can reconnect nodes. When `terminate/2` raises after
  `{:stop, reason, reply, state}`, the model now sends the reply to a
  remote caller.
- The model checks `:erpc` arguments at the caller and models worker
  exits and their effects on links and monitors. Multi-call monitors
  use private tags. Failed starts clear links remade during init.
- Unsupported cases now include certain self-directed exit signals,
  monitor options beyond `alias:` and `tag:`, and registration after
  manually changing the Registry partition link under `async_signals`.
  Regex checks reject additional ambiguous lookaround and POSIX
  patterns, including OTP 27 capture and search differences.

### Laws and examples

- Check ownership agreement, retries by request id, terminal answers,
  mailbox contents, acknowledged writes, fencing, monotonic reads,
  withdrawn versions, shutdown handoff and equivalent repair outcomes.
  The new `examples/accounting` shows how to catch missing and late replies.
- `linearizable/3` checks up to four operations including pending calls.
  New history laws check demand, cancellation, delivery accounting,
  causal order, read-your-writes and recovery within a probe bound.
- GenStage checks cover backlog, overflow, reconnect, failed producers
  and consumers, competing demand, broadcast and partition dispatch,
  and a producer-consumer pipeline feeding a ConsumerSupervisor.

### Performance and limits

- TLC uses constant atom tables, cheaper map updates and fewer repeated
  evaluations during startup and preferred steps.
- `node_steps: :together` remains experimental and off by default. Some
  scenarios fall back to a less reduced search. An endless sender may
  reach a mailbox bound before a crash is found. This is inconclusive.
- See [Distributed scenarios](guides/distributed_scenarios.md) for the
  supported operations and the limits of real-node replay.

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
