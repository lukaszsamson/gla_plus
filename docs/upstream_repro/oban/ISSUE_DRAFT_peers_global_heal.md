# `Oban.Peers.Global`: after a netsplit heals, both peers can resign at the next election

### Environment

- Oban main (5203d0c, 2.24.2); `lib/oban/peers/global.ex` is the same in v2.22.1
- Elixir 1.21.0-rc.0, Erlang/OTP 28 (kernel 10.6)
- Two nodes, `peer: Oban.Peers.Global`

### Current behavior

Two nodes, each with an Oban instance that uses `Oban.Peers.Global`.

1. Connected: one peer is the leader.
2. The nodes lose each other. At its next election each peer sees only
   its own node (`[Node.self() | Node.list()]`), takes the lock there,
   and leads. That part is what one expects of a partition.
3. The nodes connect again. Nothing happens until the next election:
   both peers still report `leader?: true`, each holding its lock on
   its own node. With the default interval that is up to 30 seconds
   with two leaders on a connected cluster.
4. At the next election:
   - if one peer's election runs before the other's, **that peer
     resigns** and the other one stays leader;
   - if the two elections overlap, **both resign**: `leader?` is
     `false` on both nodes and neither node holds a lock. There is no
     leader until the election after that, another interval later.

The reproduction below shows all three orders on two real nodes. With
both elections triggered at the same time, both peers resigned in 29 of
30 runs.

```
the next election after the heal: together
  connected, left started first: leader?       {true, false}
  partitioned, an election on each side:       {true, true}
  connected again, no election yet:            {true, true}
    locks held on each node:                   {["oban_left@127.0.0.1"], ["oban_right@127.0.0.1"]}
  after the next election (together):          {false, false}
    locks held on each node:                   {[], []}
  five more elections, together each time:     [false: false, false: false, false: false, false: false, false: false]
  one more, left then right:                   {true, false}
```

### Why

`handle_info(:election, state)` calls
`:global.set_lock({conf.name, conf.node}, [Node.self() | Node.list()], 0)`
and stores the result in `leader?`.

After the heal each peer asks both nodes. Its own node grants the
request (the peer holds that lock already), the other node refuses it
(the other peer holds it there). `:global` then releases a request that
was not granted everywhere on every node that granted it, and that
includes the node where the peer had held the lock since before the
partition (`global.erl`, `check_replies/3` and `handle_set_lock/3`). So a
refused re-election does not leave the peer where it was: it takes its
existing lock away. When both peers do this at the same moment, each
refuses the other and both end with nothing.

The same happens with no lock held at all: two connected peers whose
elections overlap each take their own node first and are refused on
the other, so both end as non-leaders. In the reproduction, once
neither peer leads, five more simultaneous elections leave it that way
every time; an election that does not overlap ends it. With
`retries = 0` that is how `:global.set_lock/3` behaves.

How often elections overlap in practice I have not measured. A lock
request takes milliseconds and the interval has jitter, so timers alone
rarely coincide. Peers that receive the same `"down"` notification do
run their elections at the same moment (`handle_info({:notification,
:leader, %{"down" => _}}, _)` goes straight to the election); I have
not reproduced that path here.

### Reproduction

One file, no database: [`peers_global_heal.exs`](peers_global_heal.exs).

```
elixir peers_global_heal.exs                     # Oban main from GitHub
OBAN_PATH=~/oban elixir peers_global_heal.exs    # a local checkout
```

It starts two `:peer` nodes, a real Oban instance on each (no queues,
no plugins, `Oban.Notifiers.PG`, a repo module that is never called),
disconnects and reconnects them with `Node.disconnect/1` and
`Node.connect/1`, and asks for elections by sending the peer the
message of its own timer (`:election`); the timers themselves are kept
out of the way with a long interval.

### Expected behavior

For the maintainers to judge; what seemed surprising:

- a peer that is leader and is refused at a re-election gives up a lock
  that nobody else got, and
- two peers can both resign, which leaves the cluster without a leader
  for an election interval (`Cron`, `Lifeline` and the other global
  plugins do not run then).

Two leaders between the heal and the next election may be acceptable as
the tail of the partition.

Directions that would change it, untested: a leader that is refused
keeps its existing lock (ask only the nodes it does not hold yet, or
take the lock back on the nodes it held); or a retry with a small
random delay instead of `retries = 0` when the peer was the leader.

### How this was found

By model checking the unmodified module on two nodes with
[GLA+](https://github.com/lukaszsamson/gla_plus) (it translates the
compiled code to TLA+ and explores the schedules): the property "after
a heal and one more election on each side there is exactly one leader"
has a counterexample, which the script above replays on real nodes.
