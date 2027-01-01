# Scenarios and properties

A scenario is a map (in an `.exs` file for `mix gla.check`, or passed to
`GlaPlus.Check.run/1`). Unknown keys and unknown bounds are errors.

A *property* is what a check asks of the runs. A *law* is a property
given as an Elixir function, which may take arguments so that several
scenarios can use it; the ready-made ones are in `GlaPlus.Laws`. In a
scenario file the paths in `files:`, `props:` and `refines:` are looked
for next to that file first.

## Processes

| Key | Meaning |
|---|---|
| `name` | Names the run directory: each run has its own, `_gla/runs/NAME.OSPID-N`, and `_gla/runs/NAME` is a link to the latest. Letters, digits, `_`, `-`. |
| `files` | Elixir source files to compile for the scenario. |
| `modules`, `ebin` | Modules that are already compiled, and the directories to load them from (a dependency, unmodified). |
| `servers` | `[name: {Module, init_arg}]`: GenServers that exist from the start. |
| `statems` | `[name: {Module, init_arg}]`: gen_statem processes that exist from the start. |
| `clients` | `[name: {Module, :function, args}]`: processes that run one function. |
| `registered` | Names of the above that can also be reached as registered atoms. |
| `keep_alive` | Clients that stay alive after their function returns (a test process, the owner of a tree). |
| `expect_exit` | `[name: reason]`: a process that is meant to end with that reason. It is then no crash. A pass needs a run in which every exit that is not normal, and every exit of a client, is named here, also with `allow_crash: true`. |
| `replay` | what a replay of a counterexample on the BEAM is expected to end with: `[client: {:ok, value} \| {:exit, reason} \| :waiting, server: {:state, value}]`; used by `mix gla.check --replay` for its verdict |

`{:pid, name}` anywhere in an argument is that process's pid. A
process name starts with a lower-case ASCII letter and has at least
two characters, all ASCII letters or digits. It becomes a TLA+ constant
with the same spelling. For example, a client named `:item` can call a
server named `:items` using `{:pid, :items}`, and a TLA+ property can
read `Result(item)` and `State(items)`. The scenario rejects names that
clash with the model's identifiers, including `state` and `last`, or with
generated names such as `spawned1`.

Processes can also be started while the scenario runs (`spawn`,
`GenServer.start_link`, a supervisor's children). Each takes one of
`max_spawns` spare identities, named `spawned1`, `spawned2`, ... in the
order they are started.

## The environment

| Key | Meaning |
|---|---|
| `stubs` | `%{{Mod, :fun, arity} => {StubMod, :fun}}`: replaces a function by one written for the model. Private functions too. See the guide [Stubs](stubs.md). |
| `app_env` | `[my_app: [key: value]]`: the application environment that `Application.get_env/2,3`, `fetch_env/2`, `fetch_env!/2` and `:application.get_env/2,3` read, on every node and during the whole run (`Application.put_env` stops the check). The environment of the VM that runs the check is not read. A key that is not listed has no value: `get_env` gives its default and `fetch_env` `:error`, and the result has a line for it among the assumptions; `fetch_env!` stops the check. Values are constants: no pid, reference, port or function. A scenario with `app_env` has no replay. |
| `shared_ets` | `true`: ETS tables are used by processes other than their owner, and every use of a table that others can see is a step. Costs states. Even with this option off, claiming a name, finding it taken and releasing it by deleting the table are separate steps. This includes private tables. |
| `nodes` | For example, `[left: [:alice], right: [:bob]]` places the initial processes on two connected nodes. New processes inherit their creator's node. Names, ETS and persistent terms are node-local. Remote sends can be in flight when a disconnect drops the connection. A remote process monitor receives `:noconnection`. Both nodes can reconnect. A send to the peer can return while its implicit connection is still pending. Scopes of `:pg` on the two nodes exchange membership updates. `:global` locks and transactions can cover one or both nodes. `:net_kernel.monitor_nodes(true)` tells a process `{:nodedown, node}` and `{:nodeup, node}`. A counterexample can be replayed on real nodes (`--replay`). Three nodes (`[a: [...], b: [...], c: [...]]`): every two of them have a link that is there or not; `Node.disconnect/1` and `Node.connect/1` take and make the link between the caller's node and the one named. With `connect_all: true`, `:global` can change other links too. By default the nodes are those of `-connect_all false`: no node is connected because a third one knows it, none is disconnected to keep partitions from overlapping. Locks can span all three nodes. Names are local by default. See the guide [Distributed scenarios](distributed_scenarios.md). |
| `node_steps` | `:together` (with `nodes`): what a process does between two uses of a shared table is one step where no other process of its node can run before it has gone on, and a step that only the process or its node can tell (a new reference, a persistent term, a `:noreply` return, ...) goes before all others. So does the start of a sleep even beside a process of the node that can run (an idle server); what the step into the sleep read is looked at again afterwards. Fewer states, the same ends of runs; the states in between are not visited. Left apart by itself where a property looks at every state (`invariants`, `cover`, `props`, `refines`, `properties`), with `async_signals`, `lifecycle`, `replay`, `registry: :source` or a clock that is not `:quiet`; done again apart when a run has a `:global` name, a link between two nodes, a node that stops, or a sleep begun first whose step would have come to something else later. Default `:apart`. |
| `ets_select` | `:both` (default) explores both endings of a full final batch in an unbound ETS hash table scan. Scanning *n* different keys separately can cost 2ⁿ combinations. For a cheaper exploratory run, `:continuation` keeps only the continuation in those batches: a run in which such a batch comes with `:"$end_of_table"` at once is not explored. A pass is then marked non-exhaustive. |
| `pg_order` | `:any` (default): on OTP 27 and 28 a check explores every order in which a `:pg` scope can tell another node the members of a group, up to *n*! for *n* members on one node, if the program can tell the order. `:by_start` assumes one order, the last started process first, and the result lists that as an assumption. See [Distributed scenarios](distributed_scenarios.md) for what it saves. |
| `ets_steps` | `:owner`: a write of an ETS table by its owner ends a step when the table has an heir (insert, delete, update, `new`, `setopts`, `give_away`). By default such a write is no step, because no other process sees the table; a callback that writes two rows is then one step, and a process that is killed is never killed between the two rows. The heir is who can tell, so tables without an heir get no extra steps (they are gone with their owner). Costs states. With `shared_ets` the tables others can see have these steps already. |
| `yield_after` | `[{Mod, :fun, arity}, ...]`: the return of each of these functions ends a step, in process code (reached inside a closure that was written without steps it stops the check as unsupported). For a server whose requests a stub does in the calling process: the place a caller can be killed is between two requests, not between two writes of one. Name the function as the code calls it; with a stub in its place the stub's return is meant. A function that is never called is an error. |
| `extra_steps_in` | `:all` (default) or a list of process names: the processes that get the steps of `ets_steps` and `yield_after`. Only a process that can be killed needs them. |
| `links` | The links there are at the start, as pairs of nodes: `[{:a, :b}, {:b, :c}]` leaves a and c without one. Default: every pair. |
| `auto_connect` | `false`: a send, a monitor or a link over a link that is not there does not make it (`-kernel dist_auto_connect never`): the message is lost, the monitor and the link end with `:noconnection`; `Node.connect/1` makes it. Default `true`: the link is made. On two nodes `:global` stops the check with `false`. |
| `connect_all` | On three nodes, set to `true` for a shared `:global` namespace. Requires all three links at the start and `auto_connect: true`. A disconnect can make OTP cut one or both remaining links. Name servers exchange registrations when the nodes reconnect. Node stops are unsupported in this mode. Default `false`. |
| `restart` | What a node has when it starts again: `[b: [bob2: {Mod, :fun, [arg]}]]`, processes written like clients (they can be in `keep_alive`, and their results are in the view under their names). A process of another node stops a node with `GlaPlus.Node.stop(node)` and starts it with `GlaPlus.Node.start(node)`; both return `:ok` when it has happened. The stop is a halt: the node's processes end (`{:exit, :"$nodedown"}` for one that had not returned) and no `terminate/2` runs; its names, tables, persistent terms, timers and `:pg` scopes are gone; monitors and links from other nodes end with `:noconnection`, node monitors and `monitor_nodes` say `nodedown`. While it is down a message to it is lost and `Node.connect/1` is `false`. After the start no link is there until something makes it; the pids of the old processes name nobody (a monitor says `:noproc`), `{name, node}` reaches the new process once it has registered. An entry is one start: for a node that starts twice, write two (`[b: [...], b: [...]]`). `{:pid, name}` of a process of `restart:` cannot be given to anybody. A process that stops its own node, `:global` together with a stop, and `lifecycle` stop the check. |
| `lifecycle` | Set to `true` to retain ordered process start and exit events in the property view. Different event orders can increase the number of distinct states. |
| `task_stream` | `:source` translates the installed Elixir's `Task.async_stream` and `Task.Supervisor.async_stream` implementations, including `stream/7` of the internal module Task.Supervised. The default is `:model`, which starts and monitors tasks as the running Elixir does: with `async_signals: true` a task that ends early can be reported as `{:exit, :noproc}` before Elixir 1.21, as on the BEAM. |
| `async_signals` | `true`: processes go on while the `EXIT` and `DOWN` messages of a death are still on their way, as on the BEAM: a process can find another one gone (`monitor` gives `:noproc`) before the `DOWN` of a monitor it already had arrives. A sender can signal another receiver while delivery is pending. Local `Process.link/1` and `Process.unlink/1` change the caller's links immediately. The peer learns of the change in order with messages from that caller. A link request that arrives after the peer exits can produce `:noproc`. A monitor installed after the target exits can report `:noproc`. Also: a timer of the program's own has fired before its message is in the mailbox (`cancel_timer/1` says `false` in between). By default a death and its messages are one moment, which is fewer states and misses that window. A plain message is not delayed: on one node it is in the receiver's mailbox when it is sent, unless a signal of the same sender is still on its way. So a pass does not cover a message that arrives after a later one of another process, which the BEAM allows and shows for a receiver with `message_queue_data: :off_heap`. `:all`: a plain message is on its way too, and its arrival is a step of its own. The messages and signals (exit, link, monitor, `DOWN`) of one sender to one receiver arrive in the order in which they were sent; those of different senders arrive in any order. This holds for `send` to a pid, a name or an alias, casts, the requests and the replies of calls, and what the library processes send. At once are, also with `:all`: a message of a process to itself (the BEAM guarantees that); a `gen_statem`'s own timeouts; the answer to an asynchronous `cancel_timer`; what a `:pg` scope tells its monitors; the answer of a start that failed; and the table that a process leaves to an heir if others cannot see the table. A timer that has fired is on its way with `true` already. `:all` has more states than `true` (few more for a small program, some tens of percent for tasks that run side by side), and a counterexample found with it can be replayed on one node (see [What a result means](what_a_result_means.md)). What goes between two nodes is on its way with and without the option (see the guide [Distributed scenarios](distributed_scenarios.md)). |
| `clock` | `false`: time is not modelled, a timer may fire at any moment. `:quiet`: there is a clock, and it moves only when no process can take a step (code takes no time). `true`: time may pass at any moment. With `:quiet` or `true`, `System.monotonic_time/0,1` reads the clock (in milliseconds, which is also the native unit); without a clock it stops the check. |
| `timer_budgets` | `%{idle: n}` for the timeout a callback returns, `%{"file.ex:LINE" => n}` for timers started at a place: how often such a timer may fire. 0 holds it. |
| `floats` | `nil`: a float stops the check. `:fractions`: floats are exact fractions; see [What a result means](what_a_result_means.md). |
| `registry` | `:model`: `Registry` is the model written for the checker. `:source`: Elixir's own `Registry` is translated (one partition; needs `shared_ets: true`): its supervisor, its partition process and its tables are part of what is explored. |

A named `:pg` scope has to be started on each participating node.
`get_local_members` reads the local group. `get_members` and
`which_groups` can lag behind a join, leave, member exit or disconnect
on the peer. On reconnection the scopes exchange their current members.
Pending updates count against the scope's mailbox bound.

For `:global.set_lock`, each requested node decides separately. A failed
request rolls back the nodes that granted it. Two concurrent requests for
both nodes can therefore both fail. A disconnected holder can remain
visible until the lock server processes its monitor notification. A retry
waits before trying all requested nodes again. With a clock,
the first delay ranges from 1 to 250 ms. Its upper limit doubles on each
retry up to 8000 ms. With unlimited retries, contention can continue until
the clock exceeds the scenario’s integer bound. An explicit request to the
disconnected peer tries to reconnect. If the connection drops before the
reply arrives, OTP ignores that node when deciding whether the lock succeeded.

Global names accept any term as a name. The model supports registration,
replacement, lookup, enumeration, send and removal, including GenServer names
of the form `{:global, name}`. Enumeration explores the possible orders
of the names. On two nodes a partition lets each node register the same
name independently. After reconnect, `:global.sync/0` waits for the name
servers to reconcile. The default resolver kills the owner on the larger
node. A caller-supplied resolver runs on the owner's node and uses one
process from `max_spawns` per invocation. The model starts the callback
directly, without separate steps for the RPC request and reply. Once
either name server abandons the exchange, the model always discards
the answer. The name server kills a local resolver, but a callback
running by RPC on a third node may still finish.
If only the RPC connection breaks, the exchange continues with the other
side's registration.

A server started under a `{:global, name}`
registers itself on one node after the other, as
`:global.register_name/2` does. A conflict between two processes of
one node and a lock of the program on the resource `:global` remain
unsupported.

`:pg.which_groups` has no order (the groups are keys of an ETS table):
every order is explored, which is six runs for three groups.

## Bounds

A run that exceeds a bound ends as `inconclusive`, never as a pass.

| Bound | Default | Meaning |
|---|---|---|
| `max_mailbox` | 4 | Messages waiting in one mailbox. |
| `min_int`, `max_int` | -8, 8 | The integers the program may compute. |
| `max_timer_fires` | 2 | How often timers without a budget of their own may fire in a run. |
| `max_call_timeouts` | 0 | How many calls with a finite timeout may time out. With 0 such calls wait. |
| `max_stack` | 16 | Return frames of one process. |
| `max_spawns` | 3 | Processes started during the run. A `Registry` is two of them (its supervisor and its partition), a `:pg` scope one. |

Each process keeps a return frame when it has work left after a call.
For example, mapping a function that sends a message over a list can
hold a frame per element. A tail-recursive loop can process the same
list in constant space. On a stack overflow the check is inconclusive.
The report lists pending returns at overflow, innermost first, including
calls made in the step that crossed the bound. Consecutive calls at the
same site are grouped. An older kernel supplied with `GLA_PRIV` may
only show the frames before that step. Increase
`bounds.max_stack` for a known finite chain. For repeated calls, check
that the recursion makes progress.

The model's integers are TLC's, of 32 bits. A comparison with a larger
integer literal (`t <= 4_294_967_295`, as in some guards of OTP) is
decided when the code is translated. Arithmetic with such a literal, or
keeping it in a term, makes the check inconclusive.

## What is checked

| Key | Meaning |
|---|---|
| `invariants` | What must hold in every state: `{Module, :function}` for an Elixir function of the view (below), `{Module, :function, args}` for one that is given arguments after the view ([A law with arguments](#a-law-with-arguments)), or the name of a state predicate of the TLA+ module `props`. |
| `finally` | `[{Module, :function}]` (or `{Module, :function, args}`): Elixir functions of the view that must hold whenever a run has ended. |
| `cover` | Predicates of the view (as for `invariants`), each maybe with a name (`[{MyProps, :retried}, partition: Laws.covers_partition(:a, :b)]`): for each, some reachable state must make it true. A check that would pass with an entry no run reached is `NOT COVERED`, not a pass. See [What the runs must reach](#what-the-runs-must-reach). |
| `cover_finally` | The same for the ends of runs: some run must end in a state that makes it true. |
| `eventually` | `[{Module, :function}]` (or `{Module, :function, args}`): predicates of the view that must be true at some state of every fair run, also of one that never ends. See [What must happen in the end](#what-must-happen-in-the-end). |
| `leads_to` | `[{{Module, :p}, {Module, :q}}]` (each maybe with `args`): in every fair run, a state in which `p` is true is followed by one in which `q` is, or is one. See [What must follow](#what-must-follow). |
| `observe` | `{Module, :function}` (or `{Module, :function, args}`): what a finished run is reported with (`terminals`), an Elixir function of the view. A list covers the runs explored within `limits`, including when a separate search collected it after a counterexample. If that search stops early, `terminals` is `nil` and `terminals_reason` says why. `true`: the TLA+ module defines `TerminalObs`. |
| `checks` | Generic checks by name, see below. |
| `refines` | Abstract specifications the model has to refine, see below. |
| `props` | A TLA+ module that `EXTENDS GlaKernel` and defines properties. What the name servers of `:global` keep while they work (the fields of `sys` whose names begin with `gn`) is no part of what a property can rely on: it is cleared as soon as no step reads it, and a release can change when. A module that reads `last` (what the step to a state was) or `vars`, or has `WF_` or `SF_`, can make many more states: `last` is in them then. |
| `properties` | Temporal formulas of that module. |
| `allow_crash` | Drops the generic `NoCrash`. |
| `skip_generic` | Accepts `"NoCrash"` and `"NoWaitCycle"`. Other names are ignored. |
| `timeout`, `translate_timeout`, `workers` | Seconds for TLC, seconds for the translation, TLC worker threads. |
| `search` | `:exhaustive` (the default): every run within the bounds. `{:random, runs: N, depth: D, seed: S}`: TLC's simulation mode, N runs of at most D steps each, every step chosen at random among those that can be taken (defaults 1000 runs, depth 100, a seed chosen and printed; the same seed makes the same runs with `workers: 1`). For a scenario whose exhaustive search does not end. A violation it finds is a counterexample like any other; finding none is `NO VIOLATION FOUND`, which is not a pass (see [What a result means](what_a_result_means.md)). Refused (`ArgumentError`) with `checks: [:one_outcome]`, `eventually`, `properties` and `refines`; no terminal observations are collected, and the steps of a node are taken apart (`node_steps`). `mix gla.check --random N [--depth D] [--seed S]` sets it. |

Checked without being asked: no process ends with an exit that is not
expected (`NoCrash`), no cycle of processes waiting for each other
(`NoWaitCycle`), no state in which processes are stuck without being
finished (reported as `Deadlock`), and that a finished run exists at
all.

A server may give a helper the caller's `from` and then call back into
the caller. The caller still waits even if the server returned
`{:noreply, state}` and made the call from a later callback. The helper
can break the cycle with `GenServer.reply(from, answer)`,
`:gen_server.reply/2`, `:gen_statem.reply/2` or a plain
`send(caller, {tag, answer})`.

`NoWaitCycle` checks local calls whose timeouts cannot fire within the
remaining budget. A reply already in the mailbox or on its way breaks
the wait. If nobody outside the cycle has a reply tag or can get one,
the check reports the cycle immediately. Otherwise, when the main
search finds no other violation, a second search asks whether an answer
is reachable from each such state. A helper that keeps the tag and loops
forever can leave the cycle stuck even though TLC sees a process that
can keep running. A third search finds the trace to an unanswered cycle.
A cycle that a process outside it ends by killing a member is still
reported, now also in programs that use `reply/2`.

Each search has the scenario's timeout. A timeout or more than 30,000
steps starting in pending cycles makes the check inconclusive. A random
search skips the follow-up, so it can miss a helper that never answers.
TLC also checks for deadlocks when `skip_generic: ["NoWaitCycle"]` is set.

## A property as an Elixir function

A property is a function of one argument, the view of the model's
state, in any module the project compiles (or one of the scenario's
`files`). It is translated like the rest of the scenario's code, so it
can use what that can: pattern matching, `Enum`, `Map`, your own
structs and functions.

```elixir
defmodule MyProps do
  # finally: when a run has ended, every increment that returned was counted
  def nothing_lost(view) do
    returned = Enum.count(view.result, fn {_name, r} -> match?({:ok, _}, r) end)
    view.state.counter == returned
  end
end

%{..., finally: [{MyProps, :nothing_lost}]}
```

The view:

| Key | Value |
|---|---|
| `state` | `%{name => state}` for the scenario's servers and state machines: what the callback last returned (`{state, data}` for a gen_statem), `nil` before `init/1` has returned. |
| `result` | `%{name => {:ok, value} \| {:exit, reason} \| :running}` for every process of the scenario. |
| `alive` | `%{name => boolean}` |
| `messages` | `%{name => [message]}`: the mailbox. A cast is `{:cast, request}`, a call `{:call, request}`. |
| `connected` | `true` while the two nodes of `nodes:` see each other (always, on one node); with three nodes, while every node sees every other. |
| `links` | The links that are there, as pairs of nodes in the order of their names: `[{:a, :b}, {:b, :c}]`. |
| `down` | The nodes that are stopped (`GlaPlus.Node.stop/1`) and have not started again, in the order of their names. `[]` on one node. |
| `pids` | `%{name => pid}` for every process of the scenario: the pid a message or a state holds, to tell whose it is. |
| `finished` | `true` when the run has ended: nothing is left to do and no timer can still fire (one whose budget is used up cannot). |
| `history` | With `lifecycle: true`, lists `{:start, pid, creator_pid}` for processes started during the run and `{:exit, pid, reason}` for processes that exit, in transition order. |
| `started` | `[{pid, alive?}]`: the processes started during the run, in the order they were started. A pid here is the pid a message or a state holds. |

A server's state is `nil` until `init/1` has returned, so a predicate
that is asked in every state (`invariants:`, `cover:`, `eventually:`,
`leads_to:`) has to take that: `view.state.counter.members` raises
there, and the check stops as `unsupported`.

Keep the function small: `x in list` on a list that is not a literal
goes through `Enum.member?/2` and its protocol, which doubles the size
of the generated module; `:lists.member/2` does not.

The function has to return `true` or `false` and nothing else. One that
raises, sends, or returns another value stops the check as
`unsupported`, with what it did: it is neither a counterexample nor a
pass. A counterexample names the function (`MyProps.nothing_lost/1`).

## What the runs must reach

A property that holds can hold because the situation it is about never
came: the retry was never made, the partition never happened, the kill
never landed between the two writes. `cover:` names what the runs must
reach, as predicates of the view; the check reports each as reached or
not.

```elixir
%{...,
  finally: [Laws.converges({MyProps, :members}, left: :ls, right: :rs)],
  cover: [
    Laws.covers_partition(:left, :right),        # some state
    {MyProps, :snapshot_installed, [:left]},     # with arguments
    retry: {MyProps, :retried}                   # a name for the report
  ],
  cover_finally: [healed: {MyProps, :healed}]}   # some end of a run
```

- `cover:` is reached when some reachable state makes the predicate
  `true`; `cover_finally:` when some end of a run does (a state where
  `finally:` would be asked). An entry is named by the name it is given,
  else by its function and arguments (`"MyProps.snapshot_installed(:left)"`).
- `result.cover` has, for each entry, `:reached`, `:not_reached` (an
  exhaustive search: no state of any run), `:not_reached_within_bounds`
  (the search was cut by a bound, see `limits`) or `:not_known` (the
  search stopped at a counterexample or a limit before it was done, or
  it was a random search, whose runs say nothing of the runs it did not
  make; an entry a random run reached is reached all the same).
- A check that would have passed, exhaustive or not, with an entry not
  reached is `:not_covered` (`NOT COVERED`), which is not a pass. A
  counterexample, an unsupported or inconclusive result and `NO
  VIOLATION FOUND` stay what they are, and list what is known.
- The predicate returns `true` or `false`, in every state it is asked
  in: anything else, or a raise, stops the check as unsupported (also
  after the entry was reached). A function that does not exist with that
  arity is an `ArgumentError`.
- It costs no run of TLC: the run that checks the properties evaluates
  the predicate in each state (on a scenario of 14 049 states, 2 entries
  added about 5 % to TLC's time). A run to a state that makes it true is
  made on demand, `GlaPlus.Check.cover_witness(result, name)`, while the
  run's directory is there (a later run of the same name deletes it).
- `cover:` looks at every state, so with it the steps of a node are not
  taken together (`node_steps`); `cover_finally:` looks at the ends of
  runs, which `node_steps: :together` keeps, and does not change it.
- `GlaPlus.Laws.covers_partition(a, b)` (both nodes up and without a
  link) and `GlaPlus.Laws.covers_node_down(node)` (the node is stopped)
  are ready-made entries.

## What must happen in the end

`finally:` asks a question of a run that has ended. A program that never
ends (a server with a ticker, a consumer that polls) has no such run.
`eventually:` asks whether something happens at all. It is experimental: a
pass rests on the kernel's own account of which steps a process can take,
which has been compared with TLC's on small programs only.

```elixir
defmodule MyProps do
  def answered(view), do: view.result.alice == {:ok, :yes}
end

%{..., eventually: [{MyProps, :answered}]}
```

In every fair run the predicate has to be `true` at some state. It need
not stay true. A run is a counterexample if it ends, gets stuck or goes
round for ever and the predicate was true in no state of it.

A run is fair if what is certain to happen does happen:

- a process that can go on does, sooner or later. That includes an exit
  signal in its code (`Process.exit/2`);
- a message, a signal or a reply that was sent arrives, between two nodes
  while they are connected;
- a timer that is due fires, whatever is on its way or goes on beside it, and
  time passes with `clock: true`. With `clock: :quiet` time passes only when no
  process can take a step: beside processes that never rest it stands still, and
  a counterexample in which somebody waits for a time says so. The BEAM has no
  such run; ask with `clock: true`;
- the end of a process is told to who watches it, and the name servers of
  `:global` and the scopes of `:pg` handle what they have.

These can happen or not, and a run in which they never do is fair too:

- a link between two nodes is cut (`Node.disconnect/1`), or a node stops or
  starts (`GlaPlus.Node.stop/1`, `start/1`): the process whose code does it
  can wait for ever before it (a cut in a callback of a `:gen_statem`, in
  `terminate/2`, or directly behind a failed call or the start of a process
  is certain);
- a call, or the start of a process, times out, within
  `max_call_timeouts`. A call that nobody answers can so wait for ever,
  and `eventually:` has a counterexample where the real call would exit.
  Say what is to happen with the answer, or give the server one;
- what is on its way between two nodes that are not connected arrives;
- `GlaPlus.Model.choose/1` gives a certain value: each one can come every
  time.

A counterexample has the trace as any other. If the run never ends,
`result.loop` is the `n` of the step the run goes back to, and the report
says

      and from here the run goes back to step 4: it repeats the steps 4 to 5 for ever

Otherwise `loop` is `nil` and the reason says that the run has ended, that
it is stuck, or which process repeats for ever a step that changes nothing.

- **Bounds.** A run that a bound cuts off is no counterexample, for nothing
  is known of what follows. A full mailbox or the like makes the check
  inconclusive, as for the other properties. With the timers' or the call
  timeouts' budget used up, a pass says that it is not exhaustive, and it is
  inconclusive if no run made the predicate true. A program that never ends
  has to come back to states it was in: one that counts up, or that makes a
  reference in each round (a call, a monitor, a timer), runs into a bound or
  does not end the search. A loop with a `receive ... after` has no such
  trouble without `clock:`.
- **Runs without an end.** With `eventually:` a check in which no run ends is
  a pass, not vacuous, unless the scenario asks something of the ends of runs
  too (`finally:`, `cover_finally:`, `observe:`, most `checks:`).
- **Cost.** The steps of a node are taken apart (`node_steps`), what is fair
  is asked at every step, and TLC then searches for cycles. Up to 2,000
  states a state is kept once for each step that led to it (two to four times
  the states). A check that comes to more starts again without that, and a
  counterexample is then found a second time to show all its steps. One of
  12,700 states took 17 s instead of 6 s, one of 41,000 51 s instead of
  17 s, one of 146,000 4 minutes instead of one. A scenario with
  `properties:`, `refines:`, `props:` or `checks: [:no_unexpected_messages]`
  always has the larger number of states: ask those in a scenario of their
  own.
- **Not with** `search: {:random, ...}` (`ArgumentError`). `--replay` writes
  no script and `--diagnose` explains nothing for such a counterexample: a
  script that ends cannot show that something never happens.
- Every other property of the scenario is checked over all runs, fair or not,
  as without `eventually:`. A state in which processes wait for ever is still
  a `Deadlock`.

### What must follow

`leads_to:` asks for an answer to each question, not for one answer in a
run. It is experimental, as `eventually:` is and for the same reason.

```elixir
defmodule MyProps do
  def asked(view, id),
    do: match?(%{asked: _}, view.state.desk) and id in view.state.desk.asked

  def answered(view, id),
    do: match?(%{answered: _}, view.state.desk) and id in view.state.desk.answered
end

%{..., leads_to: [{{MyProps, :asked, [:a]}, {MyProps, :answered, [:a]}}]}
```

In every fair run, whenever the first predicate is `true` in a state, the
second one has to be `true` in that state or in a later one. What was said of
`eventually:` holds here too: which runs are fair, the runs that a bound cuts
off, the cost, `loop`, no random search, no script and no diagnosis.

- The reason of a counterexample names the step after which the first
  predicate was true and the second never was. `result.violated.step` is the
  `n` of that step (1 is the start, which the trace does not show).
- If no run comes to a state in which the first predicate is true, the result
  is `NOT COVERED`, as for an entry of `cover:`, and not a pass.
- The predicates see states, not requests. "Some request is open" leads to
  "no request is open" is false of a correct server that always has a next
  request waiting. Ask for each request by itself, with arguments.

`Laws.answered(server: [:alice, :bob])` gives such entries for the calls of
`:alice` and `:bob` to `:server`, a GenServer or a gen_statem: every call that
the server took is answered, or its caller has ended.

```elixir
%{..., leads_to: GlaPlus.Laws.answered(server: [:alice, :bob])}
```

Each request is asked for by itself: a caller whose first call was never
answered breaks the law, whatever answers it gets later. The reason names the
request, the step in which it was made, and whether it timed out, ended
otherwise or waits for ever.

- The server has taken a call when the request has left its mailbox (a call
  that a gen_statem postpones is taken). It is answered when a reply to it is
  on its way to the waiting caller or in its mailbox, whoever sends it.
- A call that timed out is not answered, also if the answer comes later or the
  server had not taken the call yet. So with `max_call_timeouts` the law fails
  for a caller that catches the timeout and stays. A timeout is not certain, so
  a call that is never answered has a counterexample without one too.
- A server that ends without an answer breaks the law if the caller stays, and
  so does a cut between the taking and the answer. A request that was still
  in the mailbox then was not taken.
- Nothing is owed to a caller that has ended. A client that catches the exit
  and returns has ended too: keep it with `keep_alive`.

Requests of `send_request` and processes the scenario does not name are not
seen. If nothing else goes on, a call that waits for ever is reported as a
`Deadlock` first.

## Checks by name

`checks: [...]` asks for properties that need no code:

| Check | A counterexample when |
|---|---|
| `:one_outcome` | two finished runs end differently. What is compared is `observe:` if the scenario has one, else every process's result and every server's tagged state or exit reason (`{:running, state}` or `{:exit, reason}`). The result lists the outcomes; the trace is a run that ends with another than the first. |
| `:no_stray_messages` | a run has ended and a process still has a message in its mailbox (a late reply, a `DOWN` nobody took). |
| `:no_leftover_processes` | a run has ended and a process that was started during it is still alive. |
| `:no_leftover_monitors` | a run has ended and a living process still has a monitor. |
| `:no_leftover_locks` | a run has ended and a living process still holds a `:global` lock (an error path that skips `del_lock/2`). |
| `:no_leftover_timers` | a run has ended and a timer for a living process is still pending. |
| `:permanent_children_alive` | At the end of a run, a live OTP or DynamicSupervisor still records an active permanent child that is dead or awaiting restart. Intentionally stopped children and starts that returned `:ignore` may have no pid. |
| `:restart_intensity` | At the end of a run, a live supervisor records more restarts within its restart period than its configured maximum. OTP's own supervisors end before that; this is for a supervisor of one's own. |
| `:supervisors_alive` | a run has ended and a supervisor is dead: it gave up after too many restarts (it ends with `:shutdown`, which is no crash), or it was stopped. One that is meant to end goes in `expect_exit`. |
| `:no_dead_pids_in_state` | a run has ended and the state of a living server still holds the pid of a process that is dead (a client that was never monitored, a worker that was not cleaned up). The state only: not the rows of its ETS tables. |
| `:no_dead_pids_in_tables` | a run has ended and a row of an ETS table that a living process owns holds the pid of a process that is dead. |
| `:no_stale_incarnation` | a run has ended and the state of a living server, or a row of an ETS table that a living process owns, holds the pid of a process that ended because its node was stopped (`GlaPlus.Node.stop/1`): a pid of the node as it was, which names nobody when the node has started again. A process that ended for another reason is not meant; the two checks above are about those. |
| `:no_unexpected_messages` | a GenServer is sent a message that only the `handle_info/2` of `use GenServer` takes, the one that logs "received unexpected message". |

The three that look for pids search a term all the way down: tuples,
lists, maps (keys and values) and what a closure has captured. They do
not look at references (a monitor's or a timer's reference names no
process in the model's terms), at mailboxes, at process dictionaries,
at persistent terms, at what a process that is not a server has in its
variables, or at the tables of `Registry`, `:pg` and `:global`, which
the model keeps itself. Tables that the scenario's stubs turn into
state are state.

They are not on by default: a server may keep a monitor for good
reasons, and a tree keeps its workers. `:one_outcome` is the one to try
first: for the counter of [Getting started](getting_started.md) it finds the lost update
with no property written at all.

## Laws on several nodes

A law is about the scenario's own processes; that `:global` and `:pg`
do what OTP's do is a matter of the comparison with real nodes (steps
83 and 88), not of a property.

The laws that are the same for every program are in `GlaPlus.Laws`,
as entries for `finally:`, `invariants:` and `observe:`. Each is told
what to look at: the instances, one for each node (`[left: :lshard,
right: :rshard]`: the name of a process, or whatever your function
takes), and a function of yours that looks at one instance.

```elixir
alias GlaPlus.Laws

%{...,
  nodes: [left: [:lshard, :lcl], right: [:rshard, :rcl]],
  invariants: [Laws.at_most_one({MyProps, :leader?}, left: :lshard, right: :rshard)],
  finally: [
    Laws.ends_linked([:left, :right]),
    Laws.converges({MyProps, :members}, left: :lshard, right: :rshard)
  ],
  checks: [:no_stale_incarnation]}

defmodule MyProps do
  def leader?(view, shard), do: view.state[shard][:role] == :leader
  def members(view, shard), do: Enum.sort(view.state[shard].members)
end
```

| Law | Holds when |
|---|---|
| `Laws.converges(observe, instances)` | (`finally:`) every instance is observed with the same value. `observe` is `{Module, :function}`, called with the view and the instance, or `:state`, or `:result`. |
| `Laws.at_most_one(pred, instances)` | (`invariants:` or `finally:`) `pred`, called with the view and the instance, is `true` for at most one instance. |
| `Laws.exactly_one(pred, instances)` | ... for one and no other. In `finally:`, "one again". |
| `Laws.agreed_owner(holder, among, instances)` | (`finally:` or `invariants:`) every instance names the same owner, that owner is a living process, and it is one of `among` (names of processes, or `:any`). `holder` is called with the view and the instance (and the key, with `key:`). All naming nobody is false. |
| `Laws.ends_linked(nodes)` | (`finally:`) every two of the nodes that are up have a link. |
| `Laws.live_owner_kept(claims, holder, instances)` | (`finally:`) a key that a process still alive was seen to hold is, on every instance, held by such a process. `claims` is called with the view and returns `[{key, owner}]`; `holder` with the view, the instance and the key. |
| `Laws.owners(claims, holder, instances)` | (`observe:`) what `live_owner_kept` compares, for `terminals`. |
| `Laws.covers_partition(a, b)`, `Laws.covers_node_down(node)` | (`cover:`) a state in which the two nodes are up and have no link; in which the node is stopped. See [What the runs must reach](#what-the-runs-must-reach). |
| `Laws.holders_alive(holders, instances)` | (`finally:` or `invariants:`) every pid that `holders` (called with the view and the instance) returns is alive: no instance holds anything for a process that ended, such as a process of an earlier incarnation of a node. It sees what `holders` reads; `:no_stale_incarnation` searches every table without being told where. |

The following laws check calls and writes across the scenario. Each callback
receives the view.

| Law | Holds when |
|---|---|
| `Laws.at_most_once(effects, requests)` | (`invariants:` or `finally:`) what `effects` (called with the view) returns, a number or a list with its repetitions, is not more than `requests`: a number, or a function of the view that returns a number or a list (its different elements count). |
| `Laws.at_most_once_per_request(effects, requests)` | Each id in `effects` occurs once and belongs to `requests`. Both callbacks return lists of ids. Retries may repeat a request id. |
| `Laws.exclusive_execution(active)` | In `invariants:`, no two active operations use the same key. Return a list of the keys held inside the protected code, one per invocation, preserving duplicates. |
| `Laws.bounded_concurrency(active, limit)` | In `invariants:`, the list of active operations has at most `limit` entries. Repetitions count. The view includes `states`, a map from living server pids to their last callback state. Refused in `finally:`, where the operations are over. |
| `Laws.waiters_released(waiters, outcomes)` | In `finally:`, every queued attempt has exactly one observed outcome. The lists contain unique attempt ids and `{id, :reply}`, `{id, :cancelled}` or `{id, :died}` respectively. |
| `Laws.requests_accounted_for(requests, answers)` | In `finally:`, every distinct requested id occurs exactly once in the answers as `{id, {:ok, value}}` or `{id, {:error, reason}}`. No other id occurs. Both callbacks return lists. |
| `Laws.result_in(name, allowed)` | Checks the entire process result, e.g. `Laws.result_in(:alice, [{:ok, :done}, {:exit, :shutdown}])`. Crash checks still apply. |
| `Laws.live_workers(count_or_range, opts)` | Counts live processes started during the run. Use `Laws.live_workers(0..2, skip: 1)` as an invariant and `Laws.live_workers(2, skip: 1)` as a cover when the first start is always a helper. The skip counts starts, including helpers that later exit. |
| `Laws.cleanup_on_return(name, resources)` | As an invariant, the client stays alive and the selected resources are gone from its return onwards. In `finally:`, checks only the end of the run. Include the client in `keep_alive:`. |
| `Laws.resources_in_use(name, resources)` | For `cover:`, the kept client is alive with at least one of each selected resource present in the same state. |
| `Laws.quiescent_mailboxes(names)` | In `finally:`, the named processes are alive and have empty mailboxes. Keep clients alive with `keep_alive:` to inspect their mailboxes. |
| `Laws.acknowledged_writes_survive(acknowledged, retained)` | Each id acknowledged to a caller appears in the recovered data. Use `finally:` and give each write a unique id. |
| `Laws.no_resurrection(withdrawn, present)` | No id in the list of withdrawn versions is present. Use `{key, generation}` if a key may be registered again. |
| `Laws.demand_respected(history)` | Each batch fits the outstanding demand for its tag. Return a list of `{:ask, tag, count}`, `{:events, tag, ids}` and `{:cancel, tag}` in observation order. Counts are nonnegative integers. Each batch consumes one credit per id. Cancellation retires the tag and all its credits. |
| `Laws.no_events_after_cancel(history)` | No events arrive after cancellation takes effect. Uses the same history as `demand_respected/1`, without checking credits. Record cancellation at the agreed delivery boundary, with a fresh tag for each new subscription. |
| `Laws.delivery_accounted_for(accepted, delivered, dropped)` | Each accepted event is delivered or explicitly dropped once. Each callback returns event ids. Even accepted ids must be unique. For fan-out use one id per recipient. Check in `finally:` after draining. |
| `Laws.read_your_writes(history)` | Reads reflect all earlier confirmed writes by that client to that key. Return `{:write, client, key, version}` and `{:read, client, key, version}` in observation order. Versions must be comparable integers that increase on successive writes to the key. |
| `Laws.causal_delivery(history)` | Each delivery follows its dependencies at that recipient. Return `{recipient, id, predecessor_ids}` in delivery order. The scenario supplies the dependency lists. This checks order only, allowing duplicate or missing deliveries. |
| `Laws.eventually_recovered(history, bound)` | Every failed probe is followed by success within the next `bound` probes. Use in `finally:` with a list of `:up` and `:down` observations of one service. A trailing failure fails even if the bound is not exhausted. An empty list passes. This checks a finite history and assumes no fairness. |
| `Laws.monotonic_reads(reads)` | The list of `{client, key, integer_version}` in observation order never goes backwards for one client reading one key. |
| `Laws.clean_handoff(accepted, completed, handed_on)` | At shutdown each accepted request id occurs exactly once across the original worker’s completions and the successor’s takeovers. No other id occurs. |
| `Laws.fenced_writes(accepted)` | Every `{token, fence_at_acceptance}` in the list of accepted writes has `token >= fence_at_acceptance`. Both values are integers. It trusts the recorded fence. |
| `Laws.fenced_in_order(accepted)` | In the list of `{resource, token}` in acceptance order, the tokens of each resource never decrease. Resources are equal when their terms are (`==`); a store with one fence for everything gives every write the same resource. No recorded fence is needed. |
| `Laws.answered_agrees(outcome, agrees, callers)` | (`finally:` or `invariants:`) for every caller whose `outcome` (called with the view and the caller) is `{:answered, answer}`, `agrees` (the view, the caller, the answer) is `true`. `:unknown` and `:pending` are held to nothing. |
| `Laws.linearizable(history, initial, step)` | (`finally:`) the replies of up to four operations agree with some order of a sequential implementation. See below. |
| `Laws.answered(server: callers)` | (`leads_to:`, the whole list; experimental) every call that the server took from one of the callers is answered, each by its own reply, or its caller has ended. See [What must follow](#what-must-follow). |
| `Laws.covers_unanswered(outcome, agrees, callers, answer)` | (`cover:`) a state in which a caller is `:unknown` and `agrees` is true of `answer`. |
| `Laws.resources_released(names, opts)` | (`invariants:` or `finally:`) an operation that is over left nothing it made: monitors, aliases, timers, links, processes, ETS tables, names, late messages. See [What an operation leaves](#what-an-operation-leaves). |
| `Laws.no_orphan_workers(children, instances, opts)` | (`finally:` or `invariants:`) every living process that was started during the run is the child of a living owner, and no living owner has a child that is dead. The owners are `instances`; `children` is `:supervisor` (OTP's supervisors and those below them) or `{Module, :function}`, called with the view and the instance, that returns pids. See "Who owns a worker". |
| `Laws.covers_workers(children, instances)` | (`cover:`) a state in which an owner has a living child that was started during the run. |
| `Laws.membership_consistent(news, members, watchers, opts)` | (`finally:` or `invariants:`) the snapshot that a watcher got, with the notifications after it applied in their order, is the membership once all is settled, and at no time is a member told as joined that the watcher has, or as left that it does not have. `news` and `members` are `{Module, :function}`, called with the view and the watcher. See [What a watcher is told](#what-a-watcher-is-told). |
| `Laws.covers_membership(news, members, watchers, opts)` | (`cover:`) a state in which a watcher has a snapshot and at least one notification after it, and the law compares them. |
| `Laws.no_stale_routing(owners, opts)` | (`invariants:`) a request that began after its key had changed hands does not go to the old owner. `owners` returns `[{key, pid}]`. See [What an operation leaves](#what-an-operation-leaves). |
| `Laws.covers_operation(name)` | (`cover:`) a state in which a living process has completed the operation `name`. |

### What an operation leaves

Two laws are about one operation of a process, and the program says where it
begins and ends. On the BEAM the marks only write to the process dictionary:

```elixir
def fetch(server, key) do
  GlaPlus.Operation.run({:fetch, key}, fn -> GenServer.call(lookup(key), :get, 100) end)
end

%{...,
  keep_alive: [:alice],
  invariants: [
    Laws.resources_released([:fetch], allow: [:timers]),
    Laws.no_stale_routing({MyProps, :owners}, operations: [:fetch])
  ],
  cover: [fetched: Laws.covers_operation(:fetch)]}
```

`Operation.begin/1` and `Operation.finish/0` are the same without a function:
use them around code that works on ETS tables with `shared_ets: true`, whose
accesses are steps of their own only outside a function that is passed on.

An operation that raised, or whose call timed out, is over as well. One whose
process was killed is not. `allow:` takes kinds, or `{operation, kind}`, and
`keep:` a function of the view that returns what stays on purpose. A process
that was told to end and has not yet is a leftover in `invariants:` and none in
`finally:`.

A late message is one that holds a reference the operation made, also
inside the value of a reply or in what a function has kept, or the
message of a timer the operation started. That is the timer's own
message: an equal one that something else sent is not.

For `no_stale_routing` an old owner is one that was the owner of the key and,
when the operation **begins**, is dead or is not the owner any more. A request
that began before that is in flight and may go anywhere. Between the end of a
process and the start of the next one a table still has the dead process: such
a request is lost, and the law says so. `confirmed: :replaced` asks only about
requests that began when there was another owner. With this law the view also has
`names` (`%{name => pid}`, `{registry, key}` for unique registries) and `tables`
(`%{table => rows}`).

A client can time out in `Task.yield/2` and return while the task is still
running. The task might then finish on its own and the client's watchdog
timer fire. To check cleanup as soon as the client returns, use an invariant.
Require both acquisition and the return paths that matter.

```elixir
%{...,
  keep_alive: [:owner],
  cover: [busy: Laws.resources_in_use(:owner, [:monitors, :timers, :workers])],
  cover_finally: [
    cancelled: Laws.result_in(:owner, ok: :cancelled),
    completed: Laws.result_in(:owner, ok: :completed)
  ],
  invariants: [Laws.cleanup_on_return(:owner, [:monitors, :timers])],
  finally: [Laws.cleanup_on_return(:owner, [:workers])]}
```

`:monitors` checks the client's entries in the model's monitor set.
Remote monitor requests in transit and aliases are outside that set.
`:timers` checks pending timers started by the client, using the same
test as `read_timer`. Check late messages separately with
`quiescent_mailboxes/1`. The `:workers` selection counts every live
process started during the run, including helpers and unrelated processes.
Here `Task.shutdown/2` can return while its helper is still exiting, so
the example checks workers at the end. See `test/cleanup_laws_test.exs`
for the race and the BEAM control.

`resources_released/2` with a mark around the whole client function is not
the same law. It says nothing of a client that was killed, and passes for one
that exits and leaves nothing. It counts only the processes the client started
itself (not those of another client, or of its own children). Use `cleanup_on_return/2` for a client that has to come
back and a run that has to be clean then, `resources_released/2` for what
one operation leaves.

### Who owns a worker

A supervisor, or a server of your own that starts processes, stops what is in
its record and nothing else. A child whose record was lost runs until its node
stops; a record whose process is dead stands for a child that does not run.

```elixir
%{...,
  finally: [Laws.no_orphan_workers({MyProps, :children}, left: :pool, right: :pool)],
  cover: [one_ran: Laws.covers_workers({MyProps, :children}, left: :pool, right: :pool)]}

# where the record is: here an ETS table without a name, kept in the state
def children(view, name) do
  for {{^name, _node}, pid} <- view.registered,
      # (no state yet: init/1 has not returned)
      %{table: table} <- [view.states[pid]],
      {_id, child} <- view.tables[table],
      do: child
end
```

An owner is a process of the scenario or a name that is registered during the
run. A worker is every other process that was started during the run; `keep:
{Module, :function}` returns the pids of those that need no owner. With this law
the view also has `registered` (`%{name => pid}`), `states` (`%{pid => state}`)
and `tables` (`%{table => rows}`); with `nodes:` the names are `{name, node}`.

In `invariants:` the law asks when all owners are at rest, between two
callbacks with nothing on its way to them, and not while the end of a dead owner is still
being heard of or handled. So the moment between the start of a child and
its record breaks nothing (`grace: :none` asks then too). A dead owner of the scenario
owns nobody: its living workers are orphans. Owners that copy
their records to each other are right after the copy: use `finally:` and let the
scenario drive the copy.

### What a watcher is told

A process that follows a membership (a `:pg` group, the subscribers of a
topic) asks for a snapshot and gets notifications after it. A registry that
gives the two in two calls has a gap between them:

```elixir
def init(registry) do
  members = GenServer.call(registry, :members)
  # bob joins here: not in `members`, and nobody is told
  :ok = GenServer.call(registry, :subscribe)
  {:ok, %{told: [{:snapshot, members}]}}
end
```

```elixir
law = Laws.membership_consistent({MyProps, :news}, {MyProps, :members}, [nil: :alice])

%{servers: [registry: {Registry, []}, alice: {Watcher, {:pid, :registry}}],
  clients: [bob: {MyProps, :join, [{:pid, :registry}]}],
  finally: [law],
  cover: [told: Laws.covers_membership({MyProps, :news}, {MyProps, :members}, nil: :alice)]}

# what alice wrote down, the oldest first: {snapshot, [{:join | :leave, members}]}
def news(view, watcher) do
  case view.state[watcher] do
    %{told: told} -> [{:snapshot, first} | rest] = Enum.reverse(told); {first, rest}
    nil -> nil
  end
end

def members(view, _watcher), do: view.state.registry.members
```

The counterexample says which member it is and what happened to the news:

    #PID<bob> is a member, and :alice has not heard of it: neither the snapshot nor a notification has it

With the calls the other way round bob can come twice: `:alice was told in
notification 1 that #PID<bob> joined, and had it already`. A registry that
subscribes and answers with the members in one call, as `:pg.monitor/2` does,
passes.

The same holds for a connection that was lost. A watcher that asks again at
`nodeup` writes `{:snapshot, members}` among its notifications, and that
replaces what it had. That is not enough: the registry may not have
heard of the lost connection yet, and news of the first subscription then comes
on top of the new snapshot. The law finds that; a tag for each subscription
repairs it (`test/fixtures/membership221.ex`).

With `ordered: true` the order of the members counts too (`:newest_first` for
`:pg`), with `repeats: true` a member can be in more than once. `when:` takes
a function of your own for "the two can be compared now".

A check in which nothing was ever compared is `NOT COVERED` and no pass. The
reason says what was missing: `news` returned `nil` for every watcher,
`members` returned `nil`, `when:` was never true, or the nodes were apart at
every end.

To compare two recovery paths, run each scenario with the same
`observe:` function. Include the logical inputs and repaired state in
the observation. For example, return the acknowledged operations and
the owner of each key. Leave out paths, internal counters and pids
that can differ between executions. Use `cover_finally:` to require
that the intended path was exercised on each side.

    journal = GlaPlus.Check.run(journal_scenario)
    snapshot = GlaPlus.Check.run(snapshot_scenario)
    assert Laws.repair_equivalent?(journal, snapshot)

The comparison checks equality of the sets of observed ends. It raises
if a check did not pass exhaustively or has no Elixir observations.
Equal sets can still contain a bad outcome. Check the actual recovery
laws on both sides too.

For a short history, `Laws.linearizable(history, initial, step)` checks
whether a sequential implementation can account for all the replies.
Use it in `finally:` for up to four operations, completed or pending.

    finally: [Laws.linearizable({Counter, :history}, 0, {Counter, :step})]

    def history(view) do
      {:ok, first} = view.result.alice
      {:ok, second} = view.result.bob
      first ++ second
    end

    def step(n, :increment), do: {n, n + 1}
    def step(n, :read), do: {n, n}

Each client returns a list of `{start, finish, request, reply}` tuples.
Record event positions before and after the operation using a common
sequence such as `:erlang.unique_integer([:monotonic, :positive])` on
one node. Separate nodes have separate counters. The positions must be
distinct integers. The order of the list does not matter. If Alice's
increment finishes before Bob starts reading, Bob must see its effect.
If their operations overlap, either order is possible. An empty history
passes. An operation without a reply (its call timed out, its caller
was told `nodedown`) is `{start, :pending, request}`: it may take
effect at any point after its start, or never, and its reply is not
compared.

For example, after a timed-out increment, a read may legally return
either 0 or 1. In the history `[{1, :pending, :increment}, {3, 4, :read, 0},
{5, 6, :read, 1}]` the increment can take effect between the two
reads. Reversing the replies makes the history impossible. A timeout
is a caller observation and supplies no completion position for the
server. If you know the operation was rejected, record its actual
failure and teach the sequential reference that transition.

### Examples that race

Each of these directories has a program that breaks a law only in some
interleavings, and its repair. The two scenario files differ in the
program and in nothing else: the first has a counterexample, the second
passes.

| Files in `examples/` | Law | The race |
|---|---|---|
| `late_reply/charged_twice.exs`, `charged_once.exs` | `at_most_once_per_request` | a retry beside a reply that is only late |
| `stale_answer/left_in_mailbox.exs`, `nothing_left.exs` | `quiescent_mailboxes` | the late reply and the reply to the retry |
| `shared_demand/over_demand.exs`, `within_demand.exs` | `demand_respected` | two publishers that both look before either sends |
| `cancel/event_after_cancel.exs`, `cancel_is_last.exs` | `no_events_after_cancel` | a cancellation against an event being dispatched |
| `replica/stale_read.exs`, `own_read.exs` | `read_your_writes` | a read against the replication of the write |
| `transfer/stale_owner.exs`, `fenced_owner.exs` | `fenced_writes` | a transfer between an owner's check and its write |
| `shutdown/lost_job.exs`, `handed_on.exs` | `clean_handoff` | a stop against a job accepted and not done |

`test/step180_racing_laws_test.exs` (in the repository) runs them, and each first program
once more without the race, where it passes.

### Recording stream histories

Record asks, deliveries and cancellation at one boundary. For example,
use a consumer's cancellation confirmation if the producer may still
send until then. A replacement subscription needs a fresh tag. Record
independent evidence of drops, since inferring them from the missing
deliveries would make the accounting check vacuous.

For a consumer that asked once, received event 1 and then switched
subscriptions, both `demand_respected/1` and `no_events_after_cancel/1`
accept this history.

```elixir
[
  {:ask, :old, 1}, {:events, :old, [1]}, {:cancel, :old},
  {:ask, :new, 1}, {:events, :new, [2]}
]
```

Putting both events in the first batch violates demand even if the
total number of asks eventually reaches two. Giving the last event
the old tag violates cancellation. For the corresponding program see
[GenStage backlog and resubscription](distributed_scenarios.md#genstage-backlog-and-resubscription).

### Limits of the laws

- **The view is one state.** Even `eventually_recovered` checks only
  recorded probes. Pair it with coverage of an outage and a deadlock
  check. A law in
  `finally:` is about the runs that end, with what the scenario made
  happen before the end: the exchange after a heal, a turn of an
  anti-entropy timer (`timer_budgets:`), a client's last read. A run in
  which that did not happen and the nodes differ is a counterexample,
  and shows what the agreement depends on.
- **`when: :linked`** (the default) makes a law say nothing about a
  state in which two of the nodes of its instances that are up have no
  link (`view.links`); `when: :always` takes every state. A run that
  ends apart therefore passes `converges`: put `ends_linked` beside it
  to have that run reported. Only the nodes of the instances count:
  with `[a: ..., b: ...]` a third node may be apart.
- **A node that is stopped** (`view.down`) has no instance while it is
  down: its instances are not observed, not counted, and need no link.
- **`:linked` does not mean "has repaired".** After a heal the link is
  there before the program has done anything about it. `at_most_one`
  in `invariants:` fails for a program that has two leaders while
  apart, also with `:linked`: the nodes find each other again with both
  still in (`test/step89_node_laws_test.exs`). Whether there is one
  again afterwards is `exactly_one` in `finally:`. For Oban's
  `Peers.Global` that fails when both hold their next election at the
  same time: both resign (`test/step87_oban_peer_test.exs`).
- **`live_owner_kept` knows the past from what a process kept.** That a
  process held a key before the end is not in the view; `claims` reads
  it from what a client returned (`view.result`) or a server recorded.
  A holding nobody recorded is not protected, one that was given up on
  purpose is for `claims` to leave out, and an owner is a pid or the
  name of a process of the scenario that is alive at the end (a client
  in `keep_alive`). Of two live processes that claimed one key either
  may hold it.

- **`agreed_owner` is three laws in one.** Agreement alone
  (`converges`) passes when every instance names a process that has
  ended, and "one is named" asked of each instance (`exactly_one`)
  passes when each names another. It does not say which process owns,
  and "nobody" is no owner: use it where an owner has to be there
  (`finally:`), with the owner in `keep_alive` if it is a client.
- **`at_most_once` counts, and does not match.** It compares two
  numbers: effects and different requests. No effect at all passes,
  and so do two effects of one request beside none of another. It
  finds the caller that asks again after `nodedown` or a timeout only
  if the scenario has that caller and loses the reply (a process that
  takes the link away, a call with a time); "An example: asking
  again after `nodedown`" in the guide [Distributed scenarios](distributed_scenarios.md) has one.
- **Count work while the slot is held.** `bounded_concurrency` checks
  the list returned by `active` at each step. A checkout waiting in a queue
  uses no slot. Record each admission until its release and cover a state
  at capacity. If the list was empty in every state the check is
  `NOT COVERED`, with a reason that begins with `vacuous:`, unless the limit
  is 0. That the limit was never reached is not reported: the cover is for
  that. The Finch campaign reads the live pool's request records
  to distinguish loans from pending commands.
- **Keep an independent record of arrivals.** For `waiters_released`,
  keep each attempt's id even after it leaves the queue. Use a fresh id
  on retry. Both success and failure replies release a waiter. Count a
  cancellation or death only after confirmation. A timeout alone leaves
  the outcome unknown. A duplicate id or an unexpected outcome fails.
  If no run ended with a waiter in the list the check is `NOT COVERED`,
  with a reason that begins with `vacuous:`.
  The code-server campaign admits a late waiter overtaking an earlier
  one. The law requires no FIFO order and applies only to finished runs.
  Keep deadlock checking enabled and check queue cleanup separately.
- **An answer can be an error.** `requests_accounted_for` checks the
  final answers your clients record. A timeout does not say whether
  the server applied the request. A second answer may still be in the
  mailbox. Use `quiescent_mailboxes` for clients that should have no
  messages left. It checks delivered messages only. The two laws do
  not check runs that never finish. Keep the deadlock check enabled.
- **`at_most_once_per_request` sees the ids it is given.** The
  effects have to be what the server applied, not what the caller
  believes; a retry under a new id is a new request to it. The
  duplicate comes only if the scenario lets a reply be lost
  (`max_call_timeouts`, a cut link) and the caller asks again
  (`test/step133_write_laws_test.exs`).
- **`acknowledged_writes_survive` needs the crash and the recovery in
  the run.** `retained` has to come from the server started again, from
  what survived (a disk process, another node), not from a caller's
  memory; a write acknowledged and then legitimately overwritten fails
  unless `retained` still accounts for its id.
- **`fenced_writes` trusts the fence the server recorded.** It compares
  each `{token, fence}` on its own: `[{2, 0}, {1, 0}]` (token 2, then
  the stale token 1, both recorded with fence 0) passes.
  `fenced_in_order` sees only the order of acceptance and fails there.
- **`no_resurrection` sees one state.** In `finally:` an entry that came
  back and was removed again before the end passes. An id without a
  generation cannot tell a resurrection from a legitimate
  re-registration: the same id registered again fails.
- **`monotonic_reads` is only as good as the list the program
  records.** A read that is not recorded, or recorded with another
  version or out of order, says nothing; the order is the list's.
- **`linearizable` needs a complete history.** An operation left out
  never happened to it. A put that timed out but was applied has to be
  listed as `{start, :pending, request}`: left out, a read of 1 after it
  (`[{3, 4, :read, 1}]` against the initial 0) is rejected, and a wrong
  history can be accepted the same way. A caller that crashed before it
  recorded its start cannot be listed at all. More than four
  operations, pending ones included, raise.
- **`clean_handoff` does not follow the work to the end.** It does not
  check that the successor finishes what it was handed, and an
  acceptance repeated counts once: accepted `[:a, :a]` with completed
  `[:a]` passes. The lists have to come from what the processes did in
  the stop (`test/step136_handoff_test.exs`).
- **`answered_agrees` sees what your `outcome` makes of a result.** A
  caller that was told `nodedown` knows nothing: the request may have
  been lost, or handled and its reply lost. Return `:unknown` for it
  and the law asks nothing; return `{:answered, ...}` for a caller
  that concluded something from it and the law has the run where the
  server did the other. That both happen behind an `:unknown` is not
  assumed if `cover:` has `covers_unanswered` for each.

- **`resources_released` sees what the process itself made.** A monitor
  that a server has of the caller, a child that a supervisor started for
  it, `{:done, value}` without a reference of the operation, a `:global`
  lock or a process flag are not seen. A process that has ended has
  nothing left but the processes it started: use `keep_alive:`.
- **`no_orphan_workers` reads records.** The record of an owner that is
  dead does not count, also if the view still has it. It does not know who started a
  process, and tries to stop no child: have `children` return what the owner
  looks at when it stops one. Two owners of one worker are no violation. In
  `invariants:` a child whose record goes before it has ended is an orphan for
  some steps, and so is one that a helper starts and reports later.
- **`no_stale_routing` knows the owners that `owners` returned.** One
  that was never in a state's list is never an old one, and one that has
  its key again is none any more. A request that a
  helper process sends is not the operation's.

Two checks by name go with them (`checks:`, above):
`:no_stale_incarnation` for the pids of a node that stopped, and
`:no_dead_pids_in_tables`. And `checks: [:no_leftover_locks]` for a
`:global` lock that is not given back.

### A partition that heals

```elixir
scenario |> Laws.partition_heals({:left, :right}) |> GlaPlus.Check.run()
```

adds a process on the node `left` that calls `Node.disconnect(:right)`
and then `Node.connect(:right)`, at any moment the other processes
leave it (`{:a, [:b, :c]}` cuts a off from two nodes; `pause:` is a
sleep between the cut and the heal, `name:` the name of the process).
It is a client like one you could list yourself, and what the links do
is what the model does for those two calls: with `auto_connect: true` a
message sent while apart makes the link again, so a cut that lasts
needs `auto_connect: false`. `cover: [Laws.covers_partition(:left,
:right)]` beside it says that the runs did have the partition. It
multiplies the states: a cut at every
moment is cheap for two servers and much dearer for three that all
react to it.

### A law with arguments

An entry of `finally:`, `invariants:` or `observe:` is `{Module,
:function}`, called with the view, or `{Module, :function, args}`,
called with the view and then the arguments: terms as a process of the
scenario is given them, `{:pid, name}` included. The laws above are
such entries (`{GlaPlus.Laws.Distributed, :converges, [...]}`), and
your own can be: one function for the scenarios of a suite, told which
processes it is about. A counterexample names the function with its
arity, the view counted (`GlaPlus.Laws.Distributed.converges/4`), and
its `reason` says what it was given and what the view had there: the
`result` of the clients and the `state` of the servers.

A function that an entry names in its arguments as `{Module,
:function}` is called by the law with a computed call. The module is
read like the scenario's other modules, and the function has to be
exported.

## Comparing with real nodes

A model is a claim about what real nodes do; `GlaPlus.TwoNodes` and
`GlaPlus.ThreeNodes` let you test it. They start `:peer` nodes (the
calling VM need not be distributed), run one function of your module on
each, and return the results, which you compare with the model's
terminals. Compile the module's file for the peers first.

```elixir
dir = Path.join(System.tmp_dir!(), "gla_nodes_#{System.unique_integer([:positive])}")
:ok = GlaPlus.TwoNodes.compile(dir, ["test/fixtures/plan.ex"])

# model_result: the result of GlaPlus.Check.run/1 for a scenario whose
# clients are alice (on :left) and bob (on :right), with observe: a
# function of the view that returns view.result
outcomes = for t <- model_result.terminals, do: GlaPlus.TwoNodes.norm({t.alice, t.bob})

seen = for _ <- 1..5, do: GlaPlus.TwoNodes.run(dir, Fix.Plan, :node_client, :node_worker)

[] = Enum.uniq(seen) -- outcomes
File.rm_rf!(dir)
```

Pids are numbered by where they first appear, so what is compared is
which pids are the same, not who they are. A run that does not finish is
`{:not_finished, results}`; with `where: true` it also says where each
process without a result waits. `ThreeNodes.run/3` starts
the nodes with `-connect_all false` by default (`auto_connect: false` adds
`dist_auto_connect never`) and takes `links:`, `connect_all:`, `await:` and `restart:`.
`test/step83_two_nodes_beam_test.exs` and
`test/step96_three_nodes_test.exs` are complete examples.

## Refinement of an abstract specification

`refines:` says that every step of the model is a step of a small
specification written apart from the code (or no step of it at all).
The specification is a `.tla` file, or a module written with
[TLX](https://hex.pm/packages/tlx), which GLA+ asks for its TLA+; each
of its variables is given as an Elixir function of the view.

```elixir
import TLX

defspec AbstractCounter do
  variable :cnt, 0
  constant :max

  action :inc do
    guard(e(cnt < max))
    next :cnt, e(cnt + 1)
  end

  invariant :bounded, e(cnt >= 0 and cnt <= max)
end

%{...,
  refines: [
    {AbstractCounter,
     variables: %{cnt: {MyProps, :count}},   # def count(view), do: view.state.counter || 0
     constants: %{max: 2},
     invariants: [:bounded]}
  ]}
```

The specification has to define `Spec`. Values cross as plain TLA+
values: integers, booleans, atoms as strings (TLX writes an atom as a
constant; a constant the scenario does not give is its own name),
lists and tuples as sequences. Maps cross as functions when TLC can compare
their keys and the conversion preserves each distinct key. Otherwise the
checker reports the refinement as unsupported. A violation is reported as
`refines AbstractCounter` with the run in which a step of the model is
not a step of the specification; an invariant as
`AbstractCounter.bounded`. GLA+ does not depend on TLX: the project
that writes its specification with it does.

## Laws a library ships

Since a scenario and its properties are data and Elixir functions, a
library can ship them for its users' code without depending on GLA+:
see `GlaPlus.Laws`.

## Writing a property in TLA+

A property module sees the kernel's state through a few operators:

| Operator | Meaning |
|---|---|
| `State(p)` | The state a GenServer last returned; for a gen_statem the tuple `{State, Data}`. |
| `Done(c)` | The client's function has returned. |
| `Result(c)` | What it returned. |
| `Alive(p)`, `status[p].reason` | Whether the process lives, and its exit reason. |
| `Clients`, `Servers`, `Procs` | The sets of processes. |

Two things to know about what these hold:

- The exit reason of a process that an error ends is `{reason, []}`
  (the BEAM's `{reason, stacktrace}` with an empty stacktrace), of one a
  `throw` ends `{{:nocatch, value}, []}`, of one that called `exit/1`
  the reason itself. `expect_exit` takes the same terms.
- A property module extends the kernel, so every name the kernel
  defines is taken. A definition of your own with such a name is an
  error when TLC reads the module; pick another name.

Terms are records. To look inside:

| Elixir | TLA+ |
|---|---|
| `5` | `TInt(5)`, and `IntOf(x)` for the number |
| `:ok` | `TAtom("ok")`, and `AtomIs(x, "ok")` |
| `{a, b}` | `TTup(<<a, b>>)`, and `Elem(x, 1)` |
| `[a, b]` | `TList(<<a, b>>)`, and `x.l` for the sequence |
| `%{k => v}` | `MapGet(x, k)`, `HasKey(x, k)` |
| `"text"` | `TBin(<<116, 101, 120, 116>>)` |

A property that only needs the clients' results can use
`scenarios/results_props.tla`, whose `TerminalObs` is every client's
return value or exit reason; compare `result.terminals` in the test.
