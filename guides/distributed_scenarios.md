# Distributed scenarios

A scenario can place its processes on two or three nodes. The checker
then explores, besides every order of the processes' steps, messages
that are on their way between nodes, links between nodes that the
scenario's code takes away and makes again, and nodes that stop and
start again when the scenario's code says so.

The models of two and three nodes are younger than the single-node
model. Each feature below was compared with real `:peer` nodes (see
[How the model was compared with real
nodes](#how-the-model-was-compared-with-real-nodes)), but fewer programs have
run through them. A pass is a bounded check of the scenario under the
assumptions the result lists, as on one node.

## OTP support at a glance

The model explores possible schedules. Distributed replay tries one
counterexample on real peers. A replayable operation can still occur
in an order that OTP cannot reproduce. The [replay section](#replay-on-real-nodes)
explains when a script is refused and what a successful run establishes.

| Feature | Model | Distributed replay | Main limit |
|---|---|---|---|
| Pid and registered-name sends, receives | Yes | Yes | A real connection delivers earlier packets first. A cut can lose messages. |
| Links, monitors, exits and aliases | Yes | Partial | Local signals are immediate by default. Use `async_signals: true` to explore delayed delivery. OTP can deliver a disconnect notification earlier. |
| Node lists, monitors and partitions | Yes | Yes for current nodes and supported monitor options | Up to three nodes. The scenario initiates cuts. `Node.list(:known)` is unsupported. |
| Node halt and restart | Yes | Yes | Explicit starts with fresh pids. A halt skips graceful shutdown. No halt with shared three-node names. |
| GenServer calls, casts and replies | Yes | Yes, subject to timeout limits | A lost reply can hide a completed operation. |
| Remote `GenServer.stop` and supervisor shutdown | Yes | Yes | No replay of local stop, an expired shutdown timer or some races between shutdown and earlier messages. |
| `GenServer.multi_call` and `abcast` | Yes | Both, with supported timers or `:infinity` | A server counted as bad may have handled the request. |
| `:erpc` | Calls, casts, multicalls and request collections | Individual and collected requests, supported worker steps | Relative timeouts only. |
| `:rpc` and `Node.spawn` | Selected calls and unlinked spawns | Selected RPCs only | Remote spawn requires a stable connection. |
| `:global` names | Shared on two nodes and optionally on three | Default and custom resolvers, supported partition reports | Each step of a name server is one message that the real one handles. Orders that a mailbox or a connection cannot have get no script. |
| `:global` locks and transactions | Yes | Single attempts, including rollback | Retries use random delays on real peers. Some lock orders cannot be forced. |
| `:pg` | Membership, discovery, reads and monitors | No monitor replay | A scope can apply several updates together. Duplicate joins by a process are unsupported. |
| Registry | Local only | No | No distributed registry. |
| `:gen_statem` | Yes | Calls, casts and queued events | No replay of state timeouts. |
| Timers and clocks | Bounded virtual time and stubs | Selected stubs and `start_timer` calls to self of up to 2 s | A timer with steps before it fires needs at least 1 s. |
| `:sys` | Selected requests | No | A trace through OTP's system request protocol can be refused. |

## An example: two instances that each believe they hold

`examples/single_holder/holder.ex` has one instance of a GenServer on
each of two nodes. An instance is the holder when its node's name is
the least of the nodes it can see, and it decides again when it starts
and whenever `:net_kernel.monitor_nodes/1` tells it that a node went or
came:

```elixir
defmodule Example.Holder do
  use GenServer

  def init(mode) do
    :ok = :net_kernel.monitor_nodes(true)
    {:ok, {mode, holder?()}}
  end

  def handle_info({:nodedown, _node}, {mode, _}), do: {:noreply, {mode, holder?()}}
  def handle_info({:nodeup, _node}, {:recheck, _}), do: {:noreply, {:recheck, holder?()}}
  def handle_info({:nodeup, _node}, {:keep, holder}), do: {:noreply, {:keep, holder}}

  defp holder?, do: node() == Enum.min([node() | Node.list()])
end

defmodule Example.Operator do
  # takes the link to the other node away, and makes it again
  def partition(other) do
    true = Node.disconnect(node(other))
    true = Node.connect(node(other))
    :ok
  end
end
```

Two laws, as Elixir functions of the view (`view.state` has what each
server last returned, `nil` before `init/1` has returned):

```elixir
defmodule Example.HolderLaws do
  # in every state: never two holders
  def at_most_one(view), do: not (holder?(view.state.alpha) and holder?(view.state.beta))

  # when a run has ended: exactly one holder
  def exactly_one(view), do: holder?(view.state.alpha) != holder?(view.state.beta)

  defp holder?({_mode, holder}), do: holder
  defp holder?(nil), do: false
end
```

`examples/single_holder/split_brain.exs` puts `alpha` on the node
`left`, `beta` and the operator on `right`, and asks for the first law
in every state:

```elixir
%{
  name: "example_split_brain",
  files: ["holder.ex"],
  nodes: [left: [:alpha], right: [:beta, :operator]],
  servers: [alpha: {Example.Holder, :recheck}, beta: {Example.Holder, :recheck}],
  clients: [operator: {Example.Operator, :partition, [{:pid, :alpha}]}],
  invariants: [{Example.HolderLaws, :at_most_one}]
}
```

    mix gla.check examples/single_holder/split_brain.exs

```
COUNTEREXAMPLE  Example.HolderLaws.at_most_one/1: the function is false in a state that is reached
    1 [alpha   ] GlaPlus.Node.monitor(true)    (examples/single_holder/holder.ex:12)
    2 [alpha   ] nodes()    (examples/single_holder/holder.ex:20)
    3 [alpha   ] returns {:ok, {:recheck, true}}    (examples/single_holder/holder.ex:13)
    4 [beta    ] GlaPlus.Node.monitor(true)    (examples/single_holder/holder.ex:12)
    5 [operator] disconnect(:left)    (examples/single_holder/holder.ex:26)
    6 [beta    ] nodes()    (examples/single_holder/holder.ex:20)
    7 [beta    ] returns {:ok, {:recheck, true}}    (examples/single_holder/holder.ex:13)
states: 3567 generated, 927 distinct, depth 8
```

While the nodes are apart each instance sees only its own node and
holds. That is what a decision made from the nodes in sight gives; the
question is what happens when the link is back. `after_heal.exs` is the
same scenario with the second law only, checked when a run has ended
(`finally:`):

    mix gla.check examples/single_holder/after_heal.exs

```
PASS  (exhaustive for this scenario and these bounds)
states: 170697 generated, 19496 distinct, depth 22
```

Every run, whatever the order of the disconnect, the connect, the two
`init/1` calls and the `nodedown` and `nodeup` messages, ends with one
holder. `keep_after_heal.exs` starts the instances with `:keep`, which
do not decide again on `nodeup`:

    mix gla.check examples/single_holder/keep_after_heal.exs

```
COUNTEREXAMPLE  Example.HolderLaws.exactly_one/1: the function is false for a run that has ended
    1 [operator] disconnect(:left)    (examples/single_holder/holder.ex:26)
    2 [beta    ] GlaPlus.Node.monitor(true)    (examples/single_holder/holder.ex:12)
    3 [beta    ] nodes()    (examples/single_holder/holder.ex:20)
    4 [beta    ] returns {:ok, {:keep, true}}    (examples/single_holder/holder.ex:13)
    5 [operator] connect(:left)    (examples/single_holder/holder.ex:27)
    ...
   11 [beta    ] handle_info({:nodeup, :left}), returns {:noreply, {:keep, true}}    (examples/single_holder/holder.ex:18)
```

(The numbers of states are those of one run on Elixir 1.20 and OTP 28;
they can differ between versions. The output also has the time taken and
the run directory, left out here.) `test/examples_distributed_test.exs` in the
repository runs the three files. With `--replay` the two counterexamples
are written as scripts that show them on two real nodes ([Replay on real nodes](#replay-on-real-nodes), below).

## Placing processes: `nodes:`

```elixir
nodes: [left: [:alpha], right: [:beta, :operator]]
```

Every process of `servers`, `statems` and `clients` is on exactly one
node; two or three nodes. A process started during the run is on its
creator's node. `node/0` and `node/1` give the node's name as the
scenario writes it (`:left`), `Node.list/0` the other nodes it has a
link to, in the order of the terms. Names, ETS tables and persistent
terms belong to a node: a name registered on `left` is not seen on
`right`.

What the model has between nodes:

- A send to a pid or to `{name, node}`. Between two nodes a message is
  on its way for any number of steps; messages of one sender to one
  receiver arrive in the order they were sent; a message can be on its
  way when the link goes, and is then lost.
- `GenServer.call` and `GenServer.cast` to a server on another node
  ([A call to another node](#a-call-to-another-node), below).
- `GenServer.multi_call` and `:gen_server.multi_call` to a registered name.
  `GenServer.abcast` sends a cast to each listed node.
- `:erpc.call`, `:erpc.cast`, `:erpc.multicall` and asynchronous
  requests, individually or in labelled collections.
- `:rpc.call`, `cast`, `multicall`, `async_call`, `yield` and `nb_yield`.
- `Node.spawn/2,4` without links or monitors. The model sends a private
  acknowledgement with the pid. Allow a spare mailbox slot and a spawn.
  A remote spawn requires a connected peer and a scenario without cuts,
  node halts or `connect_all: true`.
- Monitors of a process of another node; a link goes and they end with
  `:noconnection`. The request is on its way to the node like a
  message, in its place among the messages of its sender: a link that
  goes can take it and the messages ahead of it, and for a process that
  has ended when it arrives `:noproc` comes back; a link that goes, or a
  node that stops, before that is back gives `:noconnection` instead
  (`test/step120_dead_monitor_test.exs`,
  `test/step129_monitor_on_its_way_test.exs`). Of a process that ends while
  it is watched: its `DOWN` is on its way like a message, so other
  processes can run (and tell the watcher of the death) before it is
  there, and a link that goes, or a node that stops, before it arrives
  makes it `:noconnection`, as real nodes do
  (`test/step122_down_in_transit_test.exs`,
  `test/step124_down_on_its_way_test.exs`).
- A death does not wait for what is on its way between nodes. A message
  can arrive after the process that sent it has ended, and the link can
  go behind that death and take the message along: the watcher has
  `:noconnection` (or the reason, from a `DOWN` that was in) and never
  the message. What a process sent to a node arrives there before the
  news of its death (`test/step126_last_message_test.exs`).
- `Process.demonitor/2` while the `DOWN` is on its way: the monitor is
  still there (`:info` is `true`) and no `DOWN` comes.
- Links between processes of two nodes (`:noconnection` when the link
  between the nodes goes, `:noproc` for a process that is gone). The
  exit signal of a process that ends is on its way like a `DOWN`, and
  is `:noconnection` when the link goes first. What `Process.link/1`
  and `Process.unlink/1` tell the other end is on its way too ([Links
  between processes of two nodes](#links-between-processes-of-two-nodes), below).
- `Process.exit/2` to a process of another node: a signal on its way,
  in its place among the messages of its sender, and lost when the link
  between the nodes goes first. `:kill` ends a process that traps exits
  (`:killed`); the reason `:kill` of a link can be trapped
  (`test/step128_links_between_nodes_test.exs`).
- `Node.monitor/2` (one `{:nodedown, node}`) and
  `:net_kernel.monitor_nodes/1` (`{:nodedown, node}` and
  `{:nodeup, node}`, on their way like messages; a `nodeup` arrives before
  anything the other node sends over the new connection). With
  `:net_kernel.monitor_nodes(true, node_type: :visible)` or
  `node_type: :all` the third element is `[node_type: :visible]`.
  All model links are visible. A subscription to `:hidden` gets no events.
- `Node.list/1` accepts `:visible`, `:connected`, `:hidden` and `:this`,
  alone or in a list. The checker orders remote nodes by name and
  appends the local node for `:this`. The order of peers on the BEAM
  can differ. Sort the list before comparing memberships.
- `:pg`: a scope on each node, started on each node that takes part.
  A scope has its own members and those of the scopes of the nodes it
  has a link to; `get_members` and `which_groups` can lag behind a
  join, leave, death or disconnect on the other node. On three nodes a
  scope does not pass on what it knows of a third node's members.
  Do not rely on the order of `get_members`. When two scopes meet, each
  tells the other all its members, on OTP 27 and 28 in the order of their
  pids and not in that of the joins. There a check explores every order of
  the members that one node has in a group, the same order wherever it is
  told. Members that joined later can be put in that order too. On OTP 29
  the order of the joins is kept.

  A program that looks at the order pays up to *n*! for *n* members of one
  node, from the read on; for a group with a monitor, from the moment the
  members are told. A stub can inspect the list inside a library call, so
  scenarios with stubs keep the ordinary read. Without stubs or a monitor,
  the check skips the permutations if each list from `:pg.get_members`
  goes straight into `length`,
  `Enum.count`, `Enum.empty?`, `in` (`Enum.member?`, `:lists.member`),
  `Enum.sort/1` (`:lists.sort`, `:lists.usort`), `MapSet.new/1`, a comparison
  with `[]` or `[pid]`, or a `case` that asks only whether it is `[]`. It can
  be in a variable, if that is used once and not inside a `fn`. Any other
  use counts as one that tells the order, so write
  `Enum.sort(:pg.get_members(scope, group))` and go on with that where the
  order does not matter. (A sorted list has one order in the model, that of
  the processes in the scenario.) Distinct states on OTP 28 of a small
  program in which one scope starts when all have joined, or both run from
  the start:

  | members | late, number only | late, `hd` | from the start, number only | from the start, `hd` | `hd` with `:by_start` |
  |---|---|---|---|---|---|
  | 2 | 404 | 468 | 8,984 | 14,552 | 404, 12,952 |
  | 3 | 804 | 1,444 | 21,400 | 50,424 | 804, 31,096 |
  | 4 | 1,604 | 7,492 | 49,688 | 284,824 (137 s) | 1,604, 72,600 (36 s) |
  | 5 | 3,204 | 64,132 (38 s) | 113,176 (51 s) | not run | 3,204, 166,040 (82 s) |

  With `pg_order: :by_start` in the scenario a scope tells its members in
  one order, the last started process first. That is what real nodes do
  while no pid number has been used again and at most 32 processes of the
  node are members in the scope. The result lists it as an assumption. Use
  it when the members on one node are many and the program looks at their
  order. On OTP 29 the option changes nothing.
  `:pg.monitor/2` and `:pg.monitor_scope/1` return the snapshot and a
  reference for subsequent join and leave messages. The same observer
  cannot monitor the same group or scope twice. Until the two scopes
  have met, joins come in one message for each group, and a process that
  has left again is not mentioned. Several processes that leave in one
  call are in one message, as the call lists them. When a link, a node or
  a scope ends there is one message for each group, in every order of the
  groups.

  Two scopes meet with two messages. A process of the scope that started
  later can join or leave between them, and the other node is told of that
  before it has the members that were there earlier. A check has these
  runs, without a monitor too: a reader can see the later member alone, or
  a group that was joined later and not the earlier one.

  | between the two messages | OTP 27 and 28 | OTP 29 |
  |---|---|---|
  | a second process joins a group | the monitor is told of it, and never of the first | told of the second, then of the first |
  | a process leaves a group of which the other scope has no member of that node | the other scope ends with `{:badkey, group}`, and so do the processes linked to it | told of the leave, without a join. If the group had nobody else, it stays in `which_groups` with no members |

  So do not derive the members from the joins alone: after the first
  message about a group, read `get_members`. A scope that ends with
  `badkey` is reported as a crash (`NoCrash`); `allow_crash: true` lets
  the check go on. In OTP 29 `:pg.leave` can also answer `:ok` twice when
  two processes make the same member leave at once, which the model does
  not have.
- `:global` names, locks and transactions (below).

`view.connected` is `true` while every node sees every other (always,
on one node); `view.links` lists the links that are there, as pairs of
nodes in the order of their names.

## A call to another node

`GenServer.call/2,3`, `:gen_server.call/2,3` and `:gen_statem.call/2,3`
to a pid of another
node, to `{name, node}` or to a `:global` name whose process is on
another node are modelled as `gen` makes them, in three steps that the
checker places among all others:

1. the caller monitors the server and sends the request, which is on
   its way like any message between nodes (with `auto_connect: true`
   the monitor makes a link that is not there);
2. the server takes the request and its callback returns: its state has
   the change;
3. the reply is on its way to the caller.

The caller waits for the reply or for the `DOWN` message of its
monitor, whichever comes first, and what it gets is what `gen` gives:

| what happens | the call |
|---|---|
| the reply arrives | returns it |
| the link goes, or the server's node stops, before the reply has arrived | exits with `{{:nodedown, node}, {GenServer, :call, [...]}}` |
| no link and none is made (`auto_connect: false`, a node that is down) | the same, and nothing was sent |
| no process has the name on that node, or the pid's process is gone | exits with `{:noproc, _}` (with `{{:nodedown, node}, _}` when the link goes before the node's answer is back) |
| the server ends before it replies | exits with `{reason, _}` |
| the time is over (with the bound `max_call_timeouts`) | exits with `{:timeout, _}` |

`nodedown` says nothing about the request: it was lost on its way, or
the server handled it and the reply was lost. A reply that is sent
after the caller was told `nodedown`, or after its timeout, is dropped
(it goes to an alias that has ended), also when the nodes have a link
again. `GenServer.cast` is a message on its way and nothing else.

A reply is the message `{tag, reply}`, whoever sends it: a plain
`send(pid, {tag, reply})` answers the call as `GenServer.reply/2`
does, also from another process than the server and from another node.

A node that is not in `nodes:` is a node that cannot be reached. A call
to `{name, node}` there exits with `nodedown`, a stop exits with it
too, and `Process.send/3` with `:noconnect` returns `:noconnect`. So it
is with `:nonode@nohost` in a scenario with nodes. A term that names no
server raises what the BEAM raises, not `noproc`:

| term | `GenServer.call`, `GenServer.stop` | `:gen_server.call` | `:gen_server.stop` |
|---|---|---|---|
| `{:ok, pid}`, `"x"`, `{pid, node()}` | error `:function_clause` | exit with `:function_clause` | error `:function_clause` |
| `{"x", node}`, a node with a name | error `:function_clause` | exit with `:badarg` | error `:badarg` |

One case differs: on the BEAM a `Process.send/3` with `:noconnect` that
comes right after a plain send to the same unreachable node returns
`:ok` while the node is still trying to connect. The model says
`:noconnect`.

## An example: asking again after `nodedown`

`examples/retry/ledger.ex` has a ledger on the node `bank` and a payer
on the node `shop` that asks again when the node was lost:

```elixir
defmodule Example.Ledger do
  use GenServer

  def init(entries), do: {:ok, entries}

  def handle_call({:add, amount}, _from, entries), do: {:reply, :ok, [amount | entries]}

  def handle_call({:add, id, amount}, _from, entries) do
    if List.keymember?(entries, id, 0),
      do: {:reply, :ok, entries},
      else: {:reply, :ok, [{id, amount} | entries]}
  end
end

defmodule Example.Payer do
  def pay(ledger, request) do
    GenServer.call(ledger, request)
  catch
    :exit, {{:nodedown, _node}, _call} -> GenServer.call(ledger, request)
  end
end

defmodule Example.Network do
  # takes the link to the ledger's node away
  def cut(ledger) do
    true = Node.disconnect(node(ledger))
    :ok
  end
end

defmodule Example.LedgerLaws do
  # in every state: the one payment is in the ledger at most once
  # (the state is nil before init/1 has returned)
  def at_most_once(view), do: length(view.state.ledger || []) <= 1
end
```

`retry.exs` lets the link go at any moment of the payment:

```elixir
%{
  name: "example_retry",
  files: ["ledger.ex"],
  nodes: [bank: [:ledger], shop: [:payer, :network]],
  servers: [ledger: {Example.Ledger, []}],
  clients: [
    payer: {Example.Payer, :pay, [{:pid, :ledger}, {:add, 10}]},
    network: {Example.Network, :cut, [{:pid, :ledger}]}
  ],
  invariants: [{Example.LedgerLaws, :at_most_once}]
}
```

    mix gla.check examples/retry/retry.exs

```
COUNTEREXAMPLE  Example.LedgerLaws.at_most_once/1: the function is false in a state that is reached
    1 [ledger    ] returns {:ok, []}    (examples/retry/ledger.ex:4)
    2 [payer     ] calls ledger with {:add, 10}    (examples/retry/ledger.ex:22)
    3 [ledger    ] has the name when a monitor of #PID<ledger> arrives, and is monitored
    4 [ledger    ] receives a mail signal
    5 [ledger    ] handle_call({:add, 10}) from payer, returns {:reply, :ok, [10]}    (examples/retry/ledger.ex:7)
    6 [network   ] disconnect(:bank)    (examples/retry/ledger.ex:31)
    7 [payer     ] receives a down signal
    8 [payer     ] the monitor of its call says that the server or the link is gone, the call exits with {{:nodedown, :bank}, {GenServer, :call, [#PID<ledger>, {:add, 10}, 5000]}}
    9 [payer     ] calls ledger with {:add, 10}    (examples/retry/ledger.ex:24)
   10 [no process] the nodes reconnect
   11 [ledger    ] has the name when a monitor of #PID<ledger> arrives, and is monitored
   12 [ledger    ] receives a mail signal
   13 [ledger    ] handle_call({:add, 10}) from payer, returns {:reply, :ok, [10, 10]}    (examples/retry/ledger.ex:7)
states: 2294 generated, 672 distinct, depth 14
```

The ledger added the entry in step 5. The link went down before the
reply arrived, so the payer received `nodedown` and tried again. In step
10 the nodes reconnect. The label `[no process]` marks a step without
an acting process. In step 13 the ledger adds the same entry again.
`retry_with_id.exs` sends `{:add, :r1, 10}`, which the ledger
adds once for the id `:r1`:

    mix gla.check examples/retry/retry_with_id.exs

```
PASS  (exhaustive for this scenario and these bounds)
states: 4256 generated, 1033 distinct, depth 22
```

Both are bounded checks of this scenario (one payment, one disconnect,
the default bounds); `test/step117_remote_call_test.exs` runs them.

`GlaPlus.Laws` has this law ready, to be told what to count and how
many different requests the scenario makes:

```elixir
invariants: [GlaPlus.Laws.at_most_once({Example.LedgerLaws, :entries}, 1)]

def entries(view), do: view.state.ledger || []
```

It gives the same two results, with the same trace
(`test/step121_laws_test.exs`). Its companion is about what the caller
may conclude: `GlaPlus.Laws.answered_agrees/3` holds a caller to what
it was answered and to nothing when it was told `nodedown` or timed
out, so a caller that takes `nodedown` for "not done" has a
counterexample (the run of steps 5 to 8 above), and
`GlaPlus.Laws.covers_unanswered/4` in `cover:` says that a `nodedown`
was seen both with the request handled and with it lost. See
[Laws on several nodes](scenarios_and_properties.md#laws-on-several-nodes).

A call to `{name, node}` has two look-ups of the name, as on the BEAM:
the server's node looks it up when the call's monitor arrives and again
when the request arrives. A server that takes the name between the two
handles a request whose caller has `:noproc`; one that gives the name
up between the two (and lives on) leaves the caller waiting until its
timeout.

What is not modelled of a call between nodes (the result lists it among
its assumptions): a link goes only where the scenario's code takes it
away.

## Checking a batch for missing and late replies

Run the packaged example from the GLA+ checkout with
`mix gla.check examples/accounting/batch.exs --exhaustive`. In a project
that depends on GLA+, use `deps/gla_plus/examples/accounting/batch.exs`.

Alice submits `[:a, :b, :a]` to Bob. The second `:a` is a retry. Bob
answers `:a` with `{:ok, 1}`, rejects `:b` with `{:error, :busy}` and
sends an end marker. Alice collects replies until the marker and returns
the requested ids and the answers. These two laws check different
parts of that exchange.

```elixir
alias Example.Accounting
alias GlaPlus.Laws

%{
  name: "example_batch",
  files: ["accounting.ex"],
  nodes: [left: [:alice], right: [:bob]],
  clients: [
    alice: {Accounting, :request, [{:pid, :bob}]},
    bob: {Accounting, :serve, [:all]}
  ],
  keep_alive: [:alice],
  finally: [
    Laws.requests_accounted_for({Accounting, :requests}, {Accounting, :answers}),
    Laws.quiescent_mailboxes([:alice])
  ]
}
```

The example passes. Change Bob's argument in a copy of the scenario
beside `accounting.ex` and run the same check again.

| Argument | What happens | Failing law |
|---|---|---|
| `:drop` | Bob omits the rejection. Alice finishes with no terminal answer for `:b`. | `requests_accounted_for/2` |
| `:late` | Bob sends another success after the marker. Alice's collected answers look correct. | `quiescent_mailboxes/1` |

Keeping Alice alive makes her mailbox observable after she returns.
The mailbox law also fails if Alice dies. Neither final check proves
that the end marker ever arrives. Keep the deadlock check enabled.

## GenStage backlog and resubscription

In `test/step159_gen_stage_test.exs` a manual consumer asks for one
event. The producer emits `[1, 2, 3]` into a stage with a two-event
buffer. After receiving event 1 the consumer replaces the subscription
using `GenStage.sync_resubscribe/4`. Its callback asks once on the new
tag. One further ask drains the buffer.

| Event received | Subscription | Buffered before the next ask |
|---|---|---|
| 1 | Original | 2 |
| 2 | Replacement | 1 |
| 3 | Replacement | 0 |

The producer's local client reads `GenStage.estimate_buffered_count/1`
between asks. Asking on the cancelled tag instead leaves event 3
buffered and the client waiting. For a history law, record the old
tag's cancellation when the consumer sees it and account for demand
on each tag separately.

A partition is different. In `test/step163_stage_failures_test.exs`,
the producer has already dispatched event 1 when the link goes down.
The consumer can see it before cancellation or miss it entirely.
After reconnecting it receives event 2 on a fresh subscription.
Resubscribing alone gives no guarantee of redelivery. The overflow
checks also show why a delivery law needs an explicit record of drops.
With capacity two and four queued events, `buffer_keep: :first` keeps
1 and 2, while `:last` keeps 3 and 4.

The same fixture also cuts the link twice **before** the producer
fulfils one outstanding request. Both sides wait for cancellation
before resubscribing. Each replacement asks for one event. The default
demand dispatcher reuses the work it already requested, so neither
replacement should cause a second `handle_demand/2` call.

The third subscription receives event 2 whether it was buffered before
resubscription or produced afterwards. Asking once more on that tag
triggers fresh demand and delivers event 3. Asking on the cancelled
second tag instead leaves both clients waiting. When checking recovery,
count the producer's callbacks separately from the consumer's asks.

## Calling several servers

`GenServer.multi_call(nodes, name, request, timeout)` monitors each
`{name, node}` and sends the request before waiting for any reply.
The monitor can establish a connection. The send cannot reopen one
that went down in between. The two-argument form uses the caller's
node and its connected peers.

One alias and one timer cover the whole call. A finite timeout uses
the scenario's timer budget. When it fires, replies already in the
mailbox still count. Later replies to the closed alias are dropped.
The result is `{replies, bad_nodes}` in the order of the requested
nodes. A missing name, a disconnected peer or a timeout can all put
a node in `bad_nodes`. A server on that list may have done the work.

The monitors have the alias as their tag: their messages are
`{alias, monitor, :process, {name, node}, reason}`, which no
`handle_info({:DOWN, ...})` takes. After a timeout OTP removes the
monitors without flushing. Where a server answered and then ended before
the timeout, its reply is in the result and that message stays in the
caller's mailbox, in the model as on the BEAM.

## Running a function on another node

`:erpc.call(node, module, function, args)` evaluates the arguments on
the caller. A worker runs the function on the destination when the
request reaches it. The result travels back in the worker's monitor
signal. The connection can fail before the worker starts or after it
has made a change. Both can give the caller `{:erpc, :noconnection}`.
Giving up the call on timeout leaves the work free to run.

The zero-argument function form works too. A local call with an
infinite timeout runs in the caller unless `always_spawn: true` is set
(OTP 28 and later). Allow one slot in `max_spawns` for each worker.
`:erpc.cast` starts work without waiting for a result. `:erpc.multicall`
returns one result per input node, including failures.

For a single `:erpc.send_request`, `wait_response` can return
`:no_response` and leave the request outstanding. `receive_response`
abandons it on timeout. A process doing its own receive can use
`check_response` to recognise the answer.

Create a collection with `:erpc.reqids_new/0`. Add requests with
`reqids_add/3` or `send_request/4,6` and take responses with
`wait_response/3`, `receive_response/3` or `check_response/3`. The label
identifies the request. Pass `true` for the last argument to remove it
from the returned collection. A receive timeout abandons the outstanding
requests. A wait timeout leaves them available for another wait.

The worker of a call or a request ends as OTP's does, with
`exit({ref, :return, value})`, or with the exception in that place. The
request's monitor reads the result from that reason. So does everybody
else: a process the function linked to the worker (a server started with
`start_link`, a `spawn_link`) ends with it when the call returns, and a
process that traps exits gets it in an `EXIT` message. It is no crash of
the worker for the `NoCrash` check. A local call without a timeout has no
worker, and the worker of a cast ends normally. The monitors of a
`multicall` have the call's reference as their tag, so their messages
are no `{:DOWN, ...}`; none is left when it returns. Module, function and
argument list are checked in the caller (`{:erpc, :badarg}`), for a cast
too. The model uses a `DOWN` for a connection failure before the spawn,
where OTP can send a `spawn_reply`. Use `check_response` to interpret
these messages. Exception stacks are empty.

Use relative timeouts or `:infinity`. An absolute `:erpc` deadline uses
the calling VM's monotonic clock. The model's shared clock cannot
represent the different epochs of real nodes, so an absolute deadline
stops the check as unsupported. With a clock, all the workers of
an `:erpc.multicall` share one deadline. Without one, the wait can time
out at any step.

Distributed replay refuses traces that depend on the clock advancing
to a start or stop timeout. Holding another process at a receive could
itself make the real timeout expire.

## Links between nodes: `links:`, `auto_connect:`, `Node.connect/1`, `Node.disconnect/1`

By default every two nodes are linked at the start. `links: [{:a, :b},
{:b, :c}]` says which links there are at the start (here none between
`a` and `c`).

A link goes and comes only where the scenario's code says so:
`Node.disconnect(node)` takes the link between the caller's node and
the one named, `Node.connect(node)` makes it; a link does not fail by
itself. To explore a partition at any moment, give a client the
disconnect; the checker places it among the other steps in every
order.

With `auto_connect: true` (the default) a send, a monitor or a link
over a link that is not there makes it, as on the BEAM. With
`auto_connect: false` it does not (the nodes of `-kernel
dist_auto_connect never`): the message is lost, the monitor and the
link end with `:noconnection`, and only `Node.connect/1` makes the
link.

By default three nodes are those of `-connect_all false`: no node is connected
because a third one knows it, and none is disconnected to keep
partitions from overlapping. So a - b and b - c without a - c can last.
On real nodes with the default settings it does not:
`prevent_overlapping_partitions` (the default since OTP 25) makes
`:global` disconnect such nodes within about 100 ms.

When a link goes, both of its nodes notice it at the same step in the
model; on real nodes one of three can hear of the cut from the third node
while it still lists the other end and takes its messages, and the result
lists that among its assumptions.

## Stopping a server or a supervision tree

A caller on another node can stop a server by pid or by `{name, node}`.
`GenServer.stop/3` monitors the process and makes a separate system
request. The server answers that request before running `terminate/2`.
`:sys.terminate/3` waits for the answer. `GenServer.stop/3` also waits for
the server to exit with the requested reason. With a clock, the two
waits share one timeout. A timeout does not withdraw a queued request,
and the server still sends its answer when it gets to it: nobody takes
it, but the send makes a link that had gone.

The model follows the OTP release it runs on. A server that ends with
the requested reason before it answers the request is a successful stop
from OTP 28 on; on OTP 27 `GenServer.stop/3` exits with
`{reason, {:sys, :terminate, args}}`. When the answer arrives and the
shared timeout is already over, `:proc_lib.stop/3` waits with a
negative timeout, which raises `:timeout_value` (OTP 27 to 29); the
model raises it too.

A lost connection can leave the caller unsure whether the server stopped.
If the link goes before the answer arrives, the system request can exit
with `{:nodedown, node}`. If the answer has arrived but the exit signal
has not, the caller can see `:noconnection` instead. A missing server
gives `:noproc`. `GenServer.stop/3` wraps the exit with the call arguments.

A process that stops itself exits with `:calling_self`. One form differs
between releases: `:gen_server.stop(self(), :calling_self, timeout)`
takes that exit for the reason it asked for and waits for its own end
on OTP 28 and 29 (it exits with `:timeout` after the time, or waits for
ever), and exits with `:calling_self` on OTP 27. The model follows the
release it runs on. `:sys.terminate/3` gives up after its timeout on
one node too.

For graceful shutdown, stop the supervisor while its node is still up.
If a child sends its remaining jobs to the caller during shutdown, wait
for that message before halting the node.

```elixir
:ok = Supervisor.stop(supervisor_pid, :shutdown)
jobs = receive do: ({:saved, jobs} -> jobs)
:ok = GlaPlus.Node.stop(node(supervisor_pid))
```

The supervisor runs OTP's shutdown code. For a static supervision tree,
children stop in reverse start order. Start a sink before the workers
that depend on it. A worker trapping exits can then hand work to the
sink in `terminate/2`. A child with `shutdown: :brutal_kill` skips this
callback.

The model can deliver a supervisor's `DOWN` ahead of a message its child
sent earlier. Replay refuses a loss that depends on that order when both
travel over the same connection. The earlier packet must pass first.
Such a trace alone does not establish a bug in OTP. Waiting for the
handoff makes the protocol independent of that ordering.

Use `GlaPlus.Laws.clean_handoff/3` in `finally:` to compare accepted ids
with completed jobs and confirmed takeovers. The example in
`test/fixtures/remote_stop.ex` uses that check with two children.
Replay on real nodes follows the stop of a process of another node (see
[Replay on real nodes](#replay-on-real-nodes)). A stop inside one node, such as `GenServer.stop`
of a process of the caller's own node in a scenario with `nodes:`, gets
no script.

## Nodes that stop and start: `restart:` and `GlaPlus.Node`

A process of another node stops a node and starts it again:

```elixir
:ok = GlaPlus.Node.stop(node(bob))
:ok = GlaPlus.Node.start(node(bob))
```

In the model the link to a stopped node is gone when `stop/1` returns. A real
node can take a moment to notice: `Node.list/0` can still have the other node
then, and a send with `:noconnect` can still say `:ok` (5 of 6 runs). The result
lists that as an assumption. Code that waits for `{:nodedown, node}` first
(`Node.monitor/2` before the stop) does the same in both.

Both return `:ok` when it has happened. `restart:` says which
processes the node has when it starts again, written like clients; an
entry is one start, so a node that starts twice has two entries. From
`test/step99_node_restart_test.exs`:

```elixir
nodes: [left: [:alice], right: [:bob]],
clients: [
  alice: {Fix.NodeRestart, :news, [{:pid, :bob}]},
  bob: {Fix.NodeRestart, :idle, [{:pid, :alice}]}
],
restart: [right: [bob2: {Fix.NodeRestart, :greets, [{:pid, :alice}]}]],
keep_alive: [:alice, :bob, :bob2]
```

The stop is a halt, not a shutdown: the node's processes end (the view
has `{:exit, :"$nodedown"}` for one that had not returned) and no
`terminate/2` runs; its names, tables, persistent terms, timers,
aliases and `:pg` scopes are gone; monitors and links from other nodes
end with `:noconnection`; node monitors and `monitor_nodes`
subscribers of the nodes it was linked to are told `nodedown`. While it
is down a message to it is lost and `Node.connect/1` returns `false`.
After the start no link is there until a send or `Node.connect/1`
makes it; the pids of the old processes name nobody (a monitor says
`:noproc`); `{name, node}` reaches the new process once it has
registered. Unique integers start again on a node that starts again,
so an integer of the new node can equal one of the old node, as on
real nodes.

A stop happens only where a process of the scenario asks for it: the
checker does not inject node failures by itself.

## `:global`

A lock request can cover one, two or three nodes. The caller sends
requests in list order before waiting for replies. Each server can
decide while the caller is still sending. A disconnect can lose a
remote decision until the reply reaches the caller. If a refusal gets
through, the caller releases the locks on the nodes that answered
`true`. OTP ignores unreachable nodes, so even a request that returned
`true` may have acquired fewer locks than requested. This also applies
to `:global.trans`.

On three nodes, choose how names are shared (including GenServer names
of the form `{:global, name}`).

- By default the nodes run with `-connect_all false`. Even with all
  three links up, each node can register the same name independently.
  Locks still reach the requested nodes. Calling `:global.sync/0` with
  connected peers or registering a pid behind a link that cannot be
  made stops the check as unsupported.
- Set `connect_all: true` to start with all three name servers in sync.
  All three links and `auto_connect: true` are required. Registrations
  are serialized, but readers can see a change on one node before it
  reaches another. If a disconnects from b, both tell c. The name
  server on c can lose one notice or receive both and request both
  disconnects. Check `view.links` to distinguish a surviving pair
  from three isolated nodes. A node stop remains unsupported in this
  mode. Pass the same option to `ThreeNodes.run/3`.

Each name server handles the end of a connection at its own moment: its
nodedown, a report of the lost connection from another node, a request
to disconnect. A registration or a lookup can come between any two of
these steps, so a node can still have the name of a process it is no
longer connected to. A registration whose name server still lists a
node it lost connects to that node again.

A server started under `{:global, name}` (GenServer, `:gen_statem`,
Supervisor) registers itself before its `init/1`, with the same steps
as `:global.register_name/2`: one node can have the name while another
does not yet, and a cut can come between. A start that finds the name
taken makes a process that ends at once, and counts for `max_spawns`.
When `init/1` gives no server the name is removed, also step by step,
before the starter is told.

A node that is asked to disconnect closes the connection. What its
processes had already sent and what was sent to it before the request
arrives, in order: messages, exit signals, links, monitors and their
`:DOWN`. What is sent to it after the request can be lost.

When two groups reconnect, the model resolves conflicting names
within the joining groups. A registration does not wait for that
exchange: after a cut both sides can register the same name, and the
exchange then resolves it (the default resolver kills one process).
The two exchanging nodes and every other member apply the result at
their own moments. Name exchange can finish before the last connection
comes up. Check `view.connected` for the full mesh. An isolated third
node keeps its own names. `:global.sync/0` waits for the caller's
unsynchronized peers. It does not guarantee that other nodes have
finished processing loss notices.

A connection can end while names are exchanged over it. A name server
that has the last message of the exchange in its mailbox by then still
applies it, before it handles its nodedown, and the monitors of the new
names connect the nodes again. So a name that its owner's node gives up
right after the cut can come back on both nodes, and a process that has
registered the name in between can be killed by the resolver, although
its registration was answered with `:yes`. A check explores both: the
message was there, or it was lost with the connection.

Two nodes that are connected again while reports of their cut are
still to be handled can each remove the other and ignore the other's
request to disconnect. They stay connected without exchanging names,
and `:global.sync/0` on either waits for ever. The check reports this
as a deadlock. Real nodes show it when name servers are slow.

Limits. Whether a name server already lists a newly connected node as
pending is not followed: where it matters both answers are explored,
which can add runs that nodes do not have. Repeated notices about one
connection and the name servers' protocol timers are abstracted.
One exchange of names is resolved and applied at a time. Real name
servers were seen with two under way only after a cut, when the end of
the exchange that was cut ran beside a whole one with the third node:
that is explored where the code can use `:global`, whether or not a name is
registered. Where it cannot, what a late message says about the nodes is left
out. After a cut while a node joins, real nodes can connect again because of
it. Every set of connections that real nodes ended with was found in the
model without it too, but not every order of events was compared. The result
lists it among its assumptions. A node that
closes a connection because another one asked for it still applies the names
and nodes which that one had sent it. Two nodes that are cut during an
exchange are connected again only when a name server has handled its messages
of it, or when nothing had been decided yet: then the process that locks may
still have been asking, and connects at once, as on real nodes. After a cut
in which the kill of a resolver, or the call for it, is lost, the model always
connects the two again; real nodes sometimes stay apart until a program
connects them.

On three nodes a session between two name servers can end on one side
only. A name server that has learned of a node from an exchange tells it
`in_sync`, and the receiver ends the session that it has with the sender.
Two things follow, on real nodes and in a check:

- **A locker that never lets go.** A connection is cut while a node joins,
  and the message arrives over the next connection. The process that locks
  for the sender takes the lock of `:global` on all nodes it lists and waits
  for an answer without a time limit; the other name server does not answer
  a session it has ended. `:global.register_name/2` and
  `re_register_name/2` then do not return on nodes that are connected and
  alive, and `:global.sync/0` does not on one of them. A check reports
  `Deadlock`. It takes no global name for this to happen. The two nodes can
  also both drop the session: then nobody holds the lock, `:global.sync/0`
  waits on one of them, and each side can register the same name.
- **A name that is erased.** A node joins two others at once, and nothing is
  cut. If the answer of one of them comes late, the joining node begins
  anew with it and forgets the names of its processes and the locks that
  they have set on it. All three nodes list each other by then, so the names
  are not sent again. `:global.whereis_name/1` stays `:undefined` on one
  node, where another process can register the name and gets `:yes`; so can a
  lock be given to a second process. `:global.sync/0` does not repair it. A
  registration of the name again by its owner (`re_register_name/2`) does,
  and so does a new connection between the two nodes. It takes name servers
  that are some milliseconds slow: it was not seen in runs without added
  delays.

Neither gets a replay script: the script holds each name server in front
of the messages of a whole exchange, and cannot put a message of a session
that is over in its place. The replay task says so and names the step.

A disconnect asked for by a program (`Node.disconnect/1`) drops messages
in flight in both directions. A lock of a program on the resource
`:global`, which the name servers use themselves, stops the check as
unsupported. These checks cost more
than others: a cut and a registration on three nodes with shared names
take some hundred thousand states.

On two nodes, `:global` needs an initial link and `auto_connect: true`.
After a partition each node can register the same name. When the nodes
find each other the name servers resolve the conflict. If the connection
drops again during a custom resolver callback, the name server cancels
the resolver. The callback can still take steps before the kill arrives.
An exchange after reconnection can start a fresh resolver, so allow a
spawn slot for each invocation.

On three nodes the callback may run by RPC on the third node. The
model starts it directly and does not schedule the RPC request and
reply as separate messages. It therefore skips races with those messages
in flight. Once either name server abandons the exchange, the model
discards the answer, even if the worker goes on and finishes. If only
the RPC connection breaks, the other side's registration wins.

A conflict between two processes of one
node is unsupported. [The environment](scenarios_and_properties.md#the-environment)
in the guide "Scenarios and properties" has the details.

On either topology a node stop while names or locks are held, or a
use of `:global` after a node has stopped, is unsupported.

## What is not modelled

Each of these stops the check as `unsupported` and names what was
reached:

- more than three nodes;
- `:erpc` absolute timeouts and `GenServer.start` or `start_link` of a process
  on another node;
- `Process.exit/2` to an alias of a process on another node;
- `:gen_server.send_request/2` to a server given as `{name, node}`;
- `:erlang.exit_signal(self(), reason)` in a GenServer or gen_statem.
  Elixir 1.21 compiles `Process.exit(self(), reason)` to this call.
  The signal can take effect between the reply and the exit of
  `{:stop, reason, reply, state}`, which are one step of the model
  (`exit/1` and `:erlang.exit(self(), reason)` take effect at once and
  are modelled);
- `monitor/3` with options other than `alias:` and `tag:`;
- `Node.spawn/2` and `/4` on another node in a scenario whose code cuts
  a link or stops a node, with `connect_all: true`, or while the two
  nodes are not connected; and `Node.spawn_link`, `Node.spawn_monitor`
  and `Node.spawn` with options, always;
- a second join of a `:pg` group by one process;
- a second `:pg.monitor` of a group, or `:pg.monitor_scope` of a scope,
  by a process that has one already;
- `Node.list(:known)`, which can include disconnected nodes,
  `:net_kernel.monitor_nodes/2` with options beyond a single
  `node_type` keyword, a second
  `monitor_nodes(true)` or `Node.monitor(node, true)` of one process,
  and the two together in one process;
- a distributed `Registry`; with `async_signals: true`,
  `Registry.register/3` or `unregister/2` of a process that has itself
  linked or unlinked the registry's partition process;
- a process that stops or starts its own node; a node started more
  often than `restart:` has entries for it; a node that stops with
  `lifecycle`;
- the `:global` cases above.

Simplifications that do not stop the check (they are in the result's
assumptions or in the notes): without `async_signals` a signal inside
one node takes effect when it is sent, and without `async_signals: :all`
a message inside one node is in the mailbox when it is sent; a message sent to a
node that has just taken the link down makes the link again and
arrives, where a real node can still lose it; a message on its way from
a node that stops is lost or has arrived before, never after.

### Links between processes of two nodes

As on the BEAM, each end of such a link has its own half, and the other
end hears of `Process.link/1` and `Process.unlink/1` when a signal
arrives, with and without `async_signals`. So a check has these runs,
which real nodes show too
(`test/step128_links_between_nodes_test.exs`):

- the link between the nodes goes before the other end has heard of
  `unlink`: that end still gets `:noconnection`, and ends if it does not
  trap exits;
- it goes before the other end has heard of `link`: only the process
  that called `link` gets `:noconnection`;
- `unlink` and then `link` again while the exit signal of the first link
  is on its way: that signal ends the second link;
- the link between the nodes goes, and a process unlinks before its
  `:noconnection` has come in: it gets none;
- the link between the nodes goes, and a process hears of that from
  another one before its own `:noconnection` has come in.

With `node_steps: :together` a check with such a link is done with the
steps apart.

A process can also call `exit(:noconnection)` on a healthy connection.
Its exit signal or `DOWN` follows its earlier messages to that node,
including messages sent to registered names. If the receiver unlinks
and links again before the exit signal arrives, the signal can end
the new link. Only a notification caused by connection loss is
discarded immediately on unlink.

### Names of another node

A name of another node (`{name, node}`) is looked up by that node when
the signal arrives: a message of `send`, a cast, a monitor, and the
monitor and the request of a call. The process that has the name then
gets it; with nobody a message is dropped and a monitor says `:noproc`.
So a process that takes the name while the message is on its way gets
it, as on real nodes (`test/step119_late_lookup_test.exs`). Three things
to know:

- Such a signal, and a monitor of a pid of another node, keeps its
  place among all the messages and monitor
  requests of its sender to that node: it arrives after those sent
  before it and before those sent after it, whoever they are for (any
  process of the node may turn out to be its receiver). That is the
  order of the one connection between two nodes. Messages of one sender
  to two processes of a node by pid have no order between them, as
  before.
- What the node sends back for a monitor that found nobody (`:noproc`;
  also for a monitor of a pid whose process is gone) has no place among
  the messages of that node's processes: of one that takes the name
  later, or of one that answers a message sent after the monitor. A
  call whose monitor finds nobody and whose request finds the server
  can so return the reply in the model, where one connection has the
  `:noproc` first; the result is the one of a server that took the
  name a little earlier.
- The process that had the name can end while the signal is on its way,
  and another can take the name before it arrives: the monitor of a
  call can so find the first server and its request the second (the
  caller exits with the reason of the first, and the second has handled
  the request). `async_signals` is not needed for that.

## Replay on real nodes

`mix gla.check FILE --replay` writes the counterexample of a scenario
with `nodes:` as a script that starts as many real nodes on this machine
and makes the same run happen:

    mix gla.replay _gla/runs/example_split_brain/replay.exs

Each process runs from one call that others can notice to the next, when
the trace says so. The connections between the nodes go through the
script, which is a relay: it holds back a connection until the step in
which the nodes connect, and what one node sends to another until the
step in which it arrives; what it still holds when the link goes is lost.
It passes the bytes of the nodes unchanged and in their order, but for
three flags of the handshake that it clears (so that it can read what a
packet is). The nodes listen on 127.0.0.1 only, with a cookie that is
drawn for the run. Every step is compared with what really happened,
and so is the end.

The script sends the processes of the program no message of its own.
What it does to the nodes besides passing packets on:

- It suspends every process of the program but the one whose step it
  is. It also suspends a scope of `:pg`, which is a process of OTP: when
  one of its updates has to arrive ahead of the trace's step (below),
  and before a step that ends a connection.
- Behind each packet that it lets through it sends a message to a
  process of its own on the receiving node, to know that the packet is
  in.
- It asks the `:global` name server and the scopes of `:pg` for their
  state (`:sys.get_state/1`), to know that they have handled what they
  were given.
- When the trace has `:global` names or the scenario `connect_all: true`,
  it installs a debug function in each `:global` name server
  (`:sys.install/2`), which holds the server in front of a message until
  the trace's step for it. It suspends the process with which `:global`
  begins an exchange of names until the trace has one, and again until
  the trace has the lock released. Where a trace has a nodedown after
  another node's report, a process of the script subscribes to the
  nodedowns in place of that name server and passes them on.
- With shared `:global` names it loads a copy of OTP's `:gen` on the
  nodes that stops before a name is registered or removed.
- A lock request of a process to the name server of its own node is not
  sent when the process sends it. The script keeps it and sends it, for
  that process, at the step in which the trace has the server handle it,
  or earlier (below).
- One connection has one order. When the trace lets a packet arrive,
  what was sent before it over the same connection arrives with it,
  ahead of its own step in the trace: a message, a monitor, a `DOWN`, a
  lock request, a lock reply, an update of `:pg`. The script is written
  only if nobody can tell (see "Some traces get no script").
- A message to a process of an earlier start of a node is passed on, and
  the node drops it, as it does without the script. The script prints a line for each thing the run has
shown, and its last line is the most that it has shown:

- `TRACE MATCHED` (never the last line): every step of the trace was
  taken on the nodes, and was what the trace says.
- `OUTCOME MATCHED` (exit status 0): and the processes ended as in the
  model's last state (results, reasons of exits, states of servers, and
  what the scenario's `replay:` expects). The property itself was not
  asked of the nodes; the line before says why.
- `REPRODUCED` (0): and the property was asked of the nodes, and is
  violated there.
- `REPRODUCED WITH DELAYED MESSAGES`, `OUTCOME MATCHED WITH DELAYED MESSAGES`
  (0): the same in a run on one node (`async_signals: :all`) in which the
  script had to keep messages back. Erlang's order of signals allows that, and a
  current OTP may never do it (see [What a result means](what_a_result_means.md)).
- `NOT REPRODUCED` (1): all steps were taken, and the end was another,
  or the property holds for what the nodes have.
- `COULD NOT REPLAY: step N: ...` (3): the first difference.

Which of the two a successful replay comes to depends on the property
the counterexample is of:

| The property | What a successful replay shows |
|---|---|
| an Elixir function of the view (`invariants:`, `finally:`, a law of `GlaPlus.Laws`) | `REPRODUCED`: the function is called with a view of what the nodes have (results, states, mailboxes, who is alive, the real pids) and is false. The view's `finished`, `connected` and `links` are those of the model's last state. Of two entries of one function, the one of the counterexample is called. |
| `Deadlock` | `REPRODUCED`: every process is let go at the end, and none goes on within `wait:` (300 ms unless `replay: [wait: ms]` says otherwise). That is an observation, not a proof that they wait for ever. |
| `NoCrash` | `REPRODUCED`: a process of the nodes has ended with a reason that is a crash, and that the scenario does not expect. |
| `checks: [:one_outcome]` | `OUTCOME MATCHED`: the property is about two runs that end differently, and the script makes one of them. One run can never confirm it. |
| other entries of `checks:` (`:no_stray_messages`, `:no_leftover_monitors`, ...) | `OUTCOME MATCHED`: what they are about (mailboxes, monitors, timers, locks, tables, supervisors at the end) is not compared with the model's. |
| an invariant or property of TLA+ (`invariants: ["Name"]`, `properties:`, `refines:`), `NoWaitCycle` | `OUTCOME MATCHED`: it is about the model's state, which the script does not rebuild. |

### What a verdict does not show

`REPRODUCED` means that the violation was seen on real nodes, at the end
of a run in which everything the script looks at was as in the trace. It
does not mean that every transition of the trace was confirmed.

| Verdict | Forced | Observed and compared | Not shown |
|---|---|---|---|
| `REPRODUCED` | the order of the steps, what `GlaPlus.Model.choose/1` gives, when packets arrive and when nodes connect, stop and start | the steps and the end as below, and the property, violated on the nodes | the list below |
| `OUTCOME MATCHED` | the same | the steps and the end | the same list, and the property |
| `... WITH DELAYED MESSAGES` | also when messages inside the node arrive | as without it | that the BEAM delays these messages by itself |
| `NOT REPRODUCED` | the same | the steps matched; the end, or the property, did not | that the violation cannot happen in another run |
| `COULD NOT REPLAY` | the steps before the one it names | those steps | anything about the violation |

At a step of a process the script compares which operation comes next and
on which line, the message of a send, call, cast or reply, the value a
function or callback returns (with the new state of the server), the
message that is taken from the mailbox, and how many processes were
started. After every step it compares who has ended and why, the
connections if the step changed them, and the timers still running. At
the end it compares results, reasons of exits and states of servers.

Not observed:

- To whom a message goes, at the step that sends it. The script compares
  sender and receiver when a packet arrives at another node, and the
  mailbox when the receiver takes the message.
- The arguments and results of other calls: `Process.monitor/1`,
  `Process.link/1`, `Process.whereis/1`, `Process.alive?/1`,
  `Process.exit/2`, a use of a shared ETS table, the start of a process.
  A wrong result shows only in what the process does next. (The answers
  of `:global`, of `:pg` and of `cancel_timer` are compared.)
- Steps at which the script does nothing: a signal inside one node, time
  that passes, a lock server that gives up the lock of a disconnected
  holder, a process that is forgotten, a request or update that arrived
  with an earlier packet, and the steps of the name servers in a trace
  without global names (the script prints how many it left out).
- A signal that nobody looks at afterwards. Its arrival could be missing
  from the script and the verdict would be the same.
- What is left at the end: messages, monitors, timers, tables and packets
  still on a connection. Only a function of the view that reads
  `messages` sees the mailboxes.
- That the run is over. `finished` in the view is the model's, and for a
  `finally:` nobody is let go on to see whether more would happen. Only
  `Deadlock` does that, for the time of `wait:`.
- Which reference, function or stack trace a term holds (below).

Limits of what can be replayed at all: no `:pg` monitors, no timer with
less than a second left at a step before it fires, no remote `Node.spawn`,
no registration of a global name that arrives late, and a script that is
killed before the VM has read it ends with status 0 and no verdict. The
last part of this section has the full list.

The comparison of steps and of the end makes no difference between two
references, two functions or two stack traces: a run in which the wrong
reference is passed around looks the same to it. An Elixir function of
the view is given the real terms.

On Unix, `mix gla.replay REPLAY.exs` runs a generated script in the
current directory and prints its output. It accepts exit status 0 only
when the script ends with a complete `REPRODUCED` or `OUTCOME MATCHED`
line (or one of these with ` WITH DELAYED MESSAGES`). A script that
exits with status 0 without that line makes the launcher exit with 2. Only standard output counts. Status 1 requires a
final `NOT REPRODUCED` line. A missing file, syntax error or other exit 1
without that verdict gives status 4. Other statuses pass through.
The default deadline is the generated distributed script's own limit
plus 10 seconds for startup and cleanup. Scripts without a declared
limit get 60 seconds including startup. Set a
different deadline with `--timeout SECONDS`. At the deadline the launcher
sends `SIGTERM` and gives the script one second to stop before using
`SIGKILL`. The deadline exits with status 124.

You can also run the script directly with `elixir REPLAY.exs`. A script
that receives `SIGTERM` or `SIGQUIT` exits with 143 or 131 respectively,
and its nodes go with it. During VM and Elixir startup, OTP can still
handle `SIGTERM` itself and exit with status 0 before the script prints
anything. When running it directly, check the last line as well as the
exit status.

For a remote stop the caller runs the real OTP call. The script controls
the delivery of its monitors, system request, answer and `DOWN` separately.
If the nodes are already disconnected and `auto_connect: false`, OTP can
consume the monitor messages before the script sees them. The script
checks the target and the actual `:nodedown` exit before the caller
handles it. It cannot observe the individual notifications in this case,
and says so: the output has a line at the step ("only the exit reason of
alice was observed"), and the line `TRACE MATCHED` names the step.

The script puts stops in a private copy of the installed supervisor code for
trees started by the scenario. This needs debug information in the
supervisor modules. A child can run its own `terminate/2` and call a
sibling before the supervisor moves on to the next child.
A server that ends with the stop's reason before it answers the stop is
followed too: the caller gets what the installed OTP gives (success from
OTP 28 on, an exit on OTP 27), and takes both of its `DOWN`s in one run
when both are there.

For `:erpc` (including labelled requests) and `GenServer.multi_call`
the script puts stops in private copies of the installed `:erpc` and
`:gen_server` modules. When the program uses `:rpc`, a private copy
calls the instrumented `:erpc` so OTP still converts the errors.
For `abcast` the script checks each send in the installed Elixir or
Erlang implementation. These copies need debug information. A remote worker runs on the destination when the
spawn request arrives. Its answer can still be lost if the connection
ends. The worker of a call ends with `exit({ref, :return, value})`, and
a process that the job linked to it ends with that reason: the script
compares it. For `multi_call` each monitor, request and reply travels
separately. `:erpc` and both multi calls monitor with a tag of their own
(`monitor(:process, x, tag: t)`), so what they get is
`{t, ref, :process, who, reason}` and no `DOWN`: the script compares the
mailbox with that message as it is.

For `:erlang.start_timer/3` to self up to 2000 ms, including the timer
inside a finite `multi_call`, the peer starts a real timer. At the step
in which it fires the script waits until the timer is over and its
message, with that reference and payload, is in the mailbox.
Cancellation checks the reference and whether cancellation succeeded.
A real timer runs while the script takes other steps. If the trace has
any between the start of a timer and the step in which it fires or is
cancelled, at least 1000 ms of the timer have to be left at each of them.
Otherwise there is no script ("a timer of 30 ms with 8 steps before it
fires is not replayed"): use a longer delay or a [stub](stubs.md). After
each such step the script checks that the timer is still running. On a
machine so busy that it is not, the run ends with `COULD NOT REPLAY: ...
the machine was too slow for this timer`.

For `:gen_statem`, replay checks the event type, content, state and data
at callback entry. Both `:handle_event_function` and `:state_functions`
work. An internal event queued with `:next_event` needs no wire packet.

An answer to an alias that is closed (`GenServer.reply` after the caller
has given up) is a send like another: when the nodes are apart it makes
the connection again, at the step in which the trace has them reconnect.

For `:global` names the peers share a namespace on two nodes, or on
three with `connect_all: true`. It waits for
the initial exchange before starting the clients. The peers call OTP's
`register_name`, `re_register_name`, `unregister_name`, `whereis_name`,
`registered_names` and `sync`. The script compares the arguments and
answers, including the order in which the caller sees several names.
It instruments the lookup and send in OTP's `:global.send/2` separately.
The script checks the names and owners on each node for a finished law.

Each step of a name server in the trace is one message that the real
name server handles at that step: the end of a connection, the `DOWN` of
a process with a name, a registration or removal, a report of a lost
connection, a request to disconnect, the exchanged names. The script
holds the server in front of such a message until then. After every step
of the trace it compares the nodes each server lists, its names and their
owners, the ends of connections it has not handled, and the reports and
kills that are on the connections, with the model's state. A report that
the trace never delivers, or a step that is missing, ends the run with
`COULD NOT REPLAY`.

A name server can handle another node's report of a lost connection
before it is told of the end of its own connection to that node. In a
trace with this order the script takes the nodedown out of that server's
mailbox and hands it over at its step. This needs two nodes that do not
connect again later in the trace. The real lock of an exchange of names
is released at the trace's step for that ("the name servers release their
lock"), except on three nodes: a locker that tells the third node of the
new names deletes its lock directly after.

When a connection ends while the exchanged names are being applied, the
script holds the name server that applies them later in front of the
message that has them, ends the connection, and lets the server go on at
the trace's step for that. The names must then be there. Where the trace
has a server lose the message, the script loses it with the connection.
The next exchange can begin on the nodes before the trace's step for it;
its results are held back until then.

A server started under `{:global, name}` registers itself before its
`init/1`. The script stops the new process in front of that registration
(and of the removal after an `init/1` that gives no server) and lets each
name server handle it at its step.

On three shared nodes a cut can make the third node disconnect too.
The script holds the real `lost_connection` and `remove_connection`
packets until their steps and checks the links on both sides, also where
the trace has a server ignore a request to disconnect. The
default resolver runs on OTP. Its kill comes from the node that
resolves, can travel over the connection, and the losing process must die
with the expected reason. For a custom
resolver the script checks the name, both owners in order and the actual
callback result on the resolving peer. Replay refuses a trace in which
a cut cancels the resolver or discards the result of its RPC.

If two nodes never use a global name in the trace, they run with
`-connect_all false`. The model still has steps of their name servers
after a cut or a reconnection. The script leaves these out and prints how
many there were.

For `:global.set_lock`, `:global.del_lock` and `:global.trans`, the script
instruments private copies of OTP's `:global` and `:gen_server` modules.
Both need debug information. The real name servers decide each request.
A real server takes its requests at once and in the order in which they
come to it; the model lets each wait. The script makes the order the
trace's. A request to another node is on the connection until the step
in which the trace has that server handle it. A request to the name
server of the caller's own node (one of several sites) is kept by the
script and sent at that step. So two callers that each ask both servers
for one resource can each be refused by the other's server, and a
competing caller can win the local lock while a remote server decides.
A request that is ahead of something else on its connection reaches the
server with it, before the trace's step: the script then first gives the
server the requests for the same resource that the trace has handled
before, and the trace's step for the early request has nothing left to
do but to see that the answer is on its way. The script can hold a reply
on the connection while another node answers or the link goes down; a
reply ahead of another packet may reach the suspended caller early if
the trace has it arrive at all. The script checks which nodes answered
and what they answered, when the caller has all answers. OTP runs the
rollback and the transaction callback.

A real name server gives up the lock of a holder on another node as soon
as the connection to that node ends. The model has a step for that
("the lock server releases a disconnected holder"), at any later moment,
and the script does nothing at that step. A trace in which the server is
asked for the resource in between, and refuses because of that lock,
gets no script.

For `:pg`, clients start real scopes and call the installed OTP functions.
At a step in which a scope receives an update of a peer the script lets
the packets of that peer's scope through, one by one, until the scope
has the membership of the model's state (all groups, in the order of
the members), and gives up after ten seconds. The step so shows that the
scope came to this membership, not that exactly one update arrived then.
It also checks each join, leave and read. For `:pg.which_groups` the
order returned by OTP must match the choices in the trace.
The script can hold the membership snapshot sent during discovery and
release subsequent updates from the peer named by each step. If a
membership update is ahead of a message to another process on the
connection, the script suspends the receiving scope while that process
runs. It also suspends a scope before a step that ends a connection to
a node with members: the scope is told of that at once, and forgets
those members at the step of the trace. Reads still use the real ETS
table, so a read between the two still finds the members, as on a node
whose scope has not run yet. A join or leave of a process of the scope's
own node is a call to the scope, which then handles what it has first: a
read between that and the trace's step for the update gets no script
where the script knows of the update (the end of a connection; a join or
leave sent ahead of another message by a scope that has exchanged its
members with this one before). Where it does not know, or if a scope
handles several updates together where the trace has a state between
them, or if a client sees a different member order, the script reports
`COULD NOT REPLAY`.

At a node stop the script halts the peer. At each start it boots a new
peer with the same name and the next clients from `restart:`, and
registers those that `registered:` names. Old pids still refer to the
previous peer; a message sent to one reaches the new node, which drops
it. A trace ending before a scheduled start can only give `OUTCOME
MATCHED` for an Elixir law because the view would need a pid for a
client that does not exist yet.

What a step that matches has shown, by the kind of step:

| A step of the trace | What the script does, and what a match shows |
|---|---|
| a step of a process (a send, a call, a return, ...) | The process is let go and stops before the same operation, at the same line, with the same message or value (references, functions and stack traces are not told apart). |
| a signal arrives | A packet of that kind between those two processes was on the connection and is handed to the node, with what was sent before it. |
| a process takes a message | The real mailbox has it, with nothing before it but what the model has before it (or what the trace allows to be passed over). |
| a step of a `:global` name server (a nodedown, a report, a request to disconnect, a registration change, applied names) | The real server was held in front of that message and has handled it now, and nothing else that the trace has a step for. The nodes it lists, its names and owners are the model's. A nodedown that the trace has after another node's report was kept by the script until now. |
| "the name servers exchange registrations" | The real servers have begun the exchange (their locker was suspended until then) and have come as far as the trace says; a kill of the default resolver was sent by the resolving node. |
| "the name servers release their lock" | The locks of `:global` were held up to here (not checked for a server whose locker told a third node: that lock can be gone earlier) and are deleted now. |
| a request to disconnect ends a connection | What the closing node sent before and the trace has arrive later is handed to the other node first. The connection is closed then. |
| "time passes" | Nothing is done. The step in which the timer fires asks for this one. |
| a timer fires | The real timer was running after the step before, and is over now. Its message, with its reference and content, is in the mailbox. |
| "the lock server on N handles the request" | The request is given to the real name server now, or was given earlier (ahead of another packet), and for a server on another node the answer is on its way back. Not shown: that the server decided at this step. |
| "the lock reply from N arrives" | The reply is handed to the caller's node, or was earlier. What it says is compared when the caller has all replies (`gl_reply`). |
| "the lock server releases a disconnected holder" | Nothing is done: the real server did so when the connection ended. |
| "the scope receives a peer membership update" | The scope has the membership of the model's state after the step. Not shown: that one update arrived at this step. |
| a node stops, a node starts again | The peer is halted; a new peer runs under the same name. |
| the nodes connect | The handshake is let through, and each node lists the other. |
| a process that has ended is forgotten (`:pg`), a `DOWN` for a monitor that found nobody | Nothing is done at this step. |

Some traces get no script, and the task prints why (`replay: not written
(cannot replay this trace: step 3: ...)`):

- A counterexample of a scenario with `nodes:` and `async_signals: :all`. (On
  one node such a counterexample is replayed, see
  [What a result means](what_a_result_means.md).)
- An order the nodes do not have. A node tells its processes at once that
  a connection has ended, and on one connection what was sent first
  arrives first. The model lets such signals be late. The trace is
  refused where it depends on that: where a receive gives up, or a server
  takes another message.
- An order of the `:global` name servers that the script cannot force. A
  registration or a lock request that the trace has a name server handle
  while the end of a connection is in its mailbox gets no script. Nor
  does a report in that place when the two nodes connect again later.
  Real nodes can have some of these orders.
- An order the `:global` name servers do not have. What name servers send each other is behind everything
  that was sent before over the same connection: a registration on three
  nodes that the trace has overtake a report of a lost connection gets
  none either, which includes most registrations made directly after a
  cut. Nor do a node that stops while the name servers are connected, a
  cut while a registration is under way, a cut during an exchange that
  has not got as far as the names being applied, or in which a third node
  takes part, names that come
  to a node without the lock of an exchange, two
  names in conflict in one exchange, and a conflict that
  `:global.random_notify_name/3` or `:global.notify_all_name/3` decides.
- A session of two `:global` name servers that has ended on one side only:
  a locker that waits for ever, and names that are erased by a late answer.
- A timer with less than 1000 ms left at a step before it fires.
- Time outside the supported timer cases, including `send_after`,
  expired stop and start deadlines, and receives over two seconds. So there is no
  script for a stop or a `:sys.get_state` that times out and is answered
  late, nor for a start that times out.
- A `:sys` request (`:sys.get_state`, `:sys.replace_state`) or another
  request that goes through OTP's `gen` module directly.
- Lock servers and scopes, for the same two reasons. A lock server that
  is asked about a resource between the step at which a request for it
  really arrives (ahead of another packet) and the step at which the
  trace has it handled; a request that real nodes hand to a server
  before another that the trace has handled first; a lock of a holder
  whose connection has ended, which the trace still has held when the
  server is asked; a read of a scope's members after a join or leave of
  its own node has made it handle an update early.
- Stubs other than the [clock and timer stubs](stubs.md) supported by replay,
  a stub whose function is not in a module of the scenario's `files:` or
  `modules:`, a remote `Node.spawn`, a `:pg` monitor, a registrar that
  reconnects through its stale list of peers, a lock that is asked for
  again after a refusal (the
  time between two attempts is random), `Registry` and a stop of a
  process of the caller's own node (`GenServer.stop`).

The real nodes have other names than the scenario's. A name in the
arguments of the scenario is given as the real one; code that has
`:left` written in it does something else there, and the script says at
which step.

## `node_steps: :together` (experimental)

```elixir
nodes: [...], node_steps: :together
```

Fewer states for what one node does by itself. What a process does
between two uses of a shared ETS table becomes one step where no other
process of its node can run before it has gone on, and a step that only
the process or its node can tell (a new reference, a unique integer, a
persistent term, a look-up of a name of the node, a new timer, the
start of a sleep, a GenServer callback that returns `:noreply`) is
taken before all other steps instead of in every order with them.
A sleep begins before all other steps even beside a process of the
node that can run (an idle server): what the step that ends in the
sleep read of its node is worked out again in every state until the
clock moves, and if it would have come to something else the check
falls back (below). Where no other process of its node can run, a
process also takes its next message, begins a receive, sends to a
process of another node (over a link that is there) and asks for
`Node.list/0` before all other steps; the message is on its way from
then on and arrives at any moment as before. The states in between are not visited, and the
result lists this among its assumptions.

It is opt-in; the default is `:apart`. The environment variable
`GLA_NODE_STEPS=1` asks for it in every scenario, and `=0` turns it off. Its soundness, that the runs
and what they end with are the same, rests on an argument written in
`priv/tla/GlaKernel.tla` (at `GlaAlone` and `GlaFirst`) and on tests
that compare the two settings (`test/step105_node_steps_test.exs`,
`test/step110_node_steps_test.exs`, and the 151 checks of the two- and
three-node tests, run both ways with the same verdicts and the same
ends of runs: 61 of them are taken together, 49 fall back and 41 do
not qualify); it has not been proved. Two
defects were found in review after the option was added. An end of a
run was lost when a node stops: such scenarios are left apart. And a
process that did one of two things for ever (sent to a pid of another
node whose process was gone, or slept for no time under the quiet
clock) went before all other steps for ever, so that a message on its
way to another process never arrived and a crash it led to was passed
over: these steps are now counted like the others that can come back
to a state, and after 16 of them in a row one state is taken with all
its steps (`test/step131_kernel_review_test.exs`). A process that sends
to a remote name forever can still fill the mailbox before another
process gets a chance to crash, and one that takes unique integers or
recurses can reach the integer or stack bound. If the reduced search
stops at any bound, at a budget or at the time limit, the checker
retries once with the steps apart and the same bounds and time limit.
This can cost a full search, and twice the time limit. The result
records what stopped the first search in
`stats.node_steps_first.why`. A retry can uncover a crash but cannot
turn that stop into a pass.

The option is ignored, and the steps stay apart, for a scenario with a
property of every state (`invariants:`, `props:`, `refines:`, `cover:`,
`properties:`, `eventually:`, `leads_to:`, a check by name that is not
about the end of a run), with `async_signals`, `lifecycle`, `replay:`,
`registry: :source`, a random search, or a clock that is not `:quiet`. When a run reaches a `:global` name or
lock, a link between processes of two nodes, a node that stops, a call
or stop request to another node, or a sleep begun first whose step
would have come to something else, the check falls back. It runs
again with the steps apart. The result gives the first attempt's state
count and the invariant that failed in `stats.node_steps_first`.
When a monitor finds nobody under a name of another node, or a link goes
or a timer of no time is started while messages of other processes are on
their way,
sending them first may have been too early: the check is done again
without the first sends and with the rest of the option
(`stats.node_steps_far`), and the first attempt was for nothing (13 of
187 checks of the node tests; each gave up early). What goes first this
way helps where a node has one busy process (Group's three-node
scenarios: 1.5 to 1.9 times fewer states) and not where a client and a
server of the node are busy together (docs/STEP41.md, "Step 127"). What is
read at the end of a run (`finally:`, `observe:`, the outcomes, a
deadlock, a crash) is found as with the steps apart. In the
measurements so far the gain is largest where the clients of a node
sleep and poll beside a server (Group's scenarios on two and three
nodes: 14 to 51 % of the states) and where a node has table work of
its own between messages; it is small for code that only sends and
receives, and two searches of three shards that did not end without
it do not end with it (docs/STEP41.md, "Step 110").

A message, a cast or a monitor to a name of another node (`{name,
node}`) and a monitor of a pid of another node
do not make the check fall back (from step 119 to step 122 they did,
and Group's scenarios, whose shards send to `{shard, node}`, were
checked apart): the node looks the name up in names that no step
taken together or first changes. That is argued in the kernel beside
the rest, and `test/step123_named_together_test.exs` and the two- and
three-node tests run both ways compare the ends of runs
(docs/STEP41.md, "Step 123", has the counts).

## How the model was compared with real nodes

The repository's tests run the same programs in the model and on real
nodes started with `:peer` (`GlaPlus.TwoNodes` and
`GlaPlus.ThreeNodes`, which are part of the library: see [Comparing
with real nodes](scenarios_and_properties.md#comparing-with-real-nodes)), usually three times
each, and
require that what the nodes show is one of the model's outcomes; most
programs have one outcome in the model, which makes this an equality.

- Two nodes (steps 83 and 88): a generator of two-node programs with
  `:pg`, `:global` names and locks and a partition in the middle; 106
  generated programs of four seeds agreed.
- A call to another node (step 117): thirteen programs, among them a
  server that commits, takes the link away and replies (the caller has
  `nodedown`, the state has the change), a node that stops while the
  caller waits, a call that times out and its late reply, and a link
  that goes while the call is made, where real nodes showed each of
  the model's three outcomes.
- `monitor_nodes/1` and `:global.trans` (step 91): five programs.
- Three nodes (step 96): fifteen programs (rings, partial links,
  reconnects, monitors and links over a missing link, `:pg`), each with
  one outcome in the model, shown by the nodes.
- Nodes that stop and start (step 99), and unique integers across a
  restart (step 103): what real nodes do was looked at first, then
  compared program by program.
- A connection cut at each point of an exchange of names (step 183): the
  name servers of the three OTP releases were held in front of one
  message after the other, and what they did with it after the cut was
  written down. The programs in which a name comes back are replayed
  on real nodes by the tests. The scripts are in
  `test/support/probes/global`.
- Sessions that end on one side (step 184): the schedules of the locker
  that never lets go and of the erased name were forced on the three
  releases, and what ends them was tried. The hang was watched for 125
  seconds. The connections that three real nodes without any global name
  ended with after a cut (720 runs on each release), and the calls that did
  not return, were looked for in the model with random searches, and all
  of them were found.

Not compared with real nodes, among others: the order of `Node.list/0`
(the tests sort it), a `:pg` member seen from a third node across a
restart, timers of a stopped node, and a node that stops while a link to
it is being made. The
development notes
([docs/STEP41.md](https://github.com/lukaszsamson/gla_plus/blob/main/docs/STEP41.md),
steps 83 to 105) list what was compared and what was not.
