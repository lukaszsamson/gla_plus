# Getting started

GLA+ checks how processes interact. You give it ordinary Elixir modules
and a small scenario (which processes exist and what the clients do); it
translates the code to TLA+ and lets the TLC model checker try every
order in which the processes can take their steps.

This walks through the example in `examples/counter`: a lost update, the
schedule that produces it, the same schedule on the BEAM, and the repair.

## What you need

- One of the three supported pairs: Elixir 1.19 on Erlang/OTP 27,
  Elixir 1.20 on OTP 28, or Elixir 1.21 on OTP 29.
- A JDK, version 11 or newer. `GLA_JAVA` names the `java` to use;
  otherwise Homebrew's OpenJDK and the `java` on the path are tried.
- Nothing else. On first use `tla2tools.jar` (TLC 1.7.4) is downloaded
  into the user's cache directory and installed only if its SHA-256 is
  the pinned one. `GLA_TLA2TOOLS` names a jar of your own.

Runs are written under `_gla/` in the directory you run from; add it to
`.gitignore`. All switches and environment variables are listed in
[Commands and environment](commands.md).

## The code

`examples/counter/counter.ex`:

```elixir
defmodule Example.Counter do
  use GenServer

  def init(n), do: {:ok, n}
  def handle_call(:read, _from, n), do: {:reply, n, n}
  def handle_call({:write, value}, _from, _n), do: {:reply, :ok, value}
  def handle_call(:inc, _from, n), do: {:reply, :ok, n + 1}
end

defmodule Example.Client do
  def increment(counter) do
    n = GenServer.call(counter, :read)
    GenServer.call(counter, {:write, n + 1})
  end

  def increment_atomically(counter), do: GenServer.call(counter, :inc)
end
```

## The scenario

`examples/counter/lost_update.exs` is plain data: one server, two
clients that each run `Example.Client.increment/1`, and the property.

```elixir
%{
  name: "example_lost_update",
  files: ["counter.ex"],
  servers: [counter: {Example.Counter, 0}],
  clients: [
    alice: {Example.Client, :increment, [{:pid, :counter}]},
    bob: {Example.Client, :increment, [{:pid, :counter}]}
  ],
  bounds: %{max_int: 2},
  props: "counter_props.tla",
  invariants: ["NoLostIncrement"],
  observe: true
}
```

`{:pid, :counter}` stands for the pid of the process named `counter`.
The property is a few lines of TLA+ (`counter_props.tla`):

```tla
EXTENDS GlaKernel

CounterValue == IntOf(State(counter))
AllDone == \A c \in Clients : Done(c)
NoLostIncrement == AllDone => CounterValue = Cardinality(Clients)
TerminalObs == CounterValue
```

`State(p)` is the state a server last returned, `Done(c)` holds when a
client's function has returned, `Result(c)` is what it returned.
`TerminalObs` is what a finished run is reported with.

## Run it

Run from the checkout or prefix the example paths with `deps/gla_plus/`
in a project that depends on GLA+. The scenario loads its source and
property files relative to its own directory.

    mix gla.check examples/counter/lost_update.exs --replay

```
COUNTEREXAMPLE  NoLostIncrement
    1 [counter] returns {:ok, 0}    (examples/counter/counter.ex:6)
    2 [alice  ] calls counter with :read    (examples/counter/counter.ex:15)
    3 [counter] handle_call(:read) from alice, returns {:reply, 0, 0}    (examples/counter/counter.ex:7)
    4 [bob    ] calls counter with :read    (examples/counter/counter.ex:15)
    5 [counter] handle_call(:read) from bob, returns {:reply, 0, 0}    (examples/counter/counter.ex:7)
    6 [alice  ] got reply 0, calls counter with {:write, 1}    (examples/counter/counter.ex:16)
    ...
terminal observations: 1, 2
states: 87 generated, 60 distinct, depth 12
```

The output goes on with the times, the run directory and the replay
script. Both clients read 0 and both write 1. The terminal observations say the
counter ends at 1 in some runs and at 2 in others.

## The same schedule on the BEAM

On one node replay is for scenarios without stubs: the script runs the real modules,
so for a scenario with `stubs:` it is not written (`mix gla.check` prints
`replay: not written` and why). This one qualifies. (A scenario with
`nodes:` is replayed on real nodes, see the guide
[Distributed scenarios](distributed_scenarios.md#replay-on-real-nodes).)

`--replay` wrote `_gla/runs/example_lost_update/replay.exs`: a script
that starts the same processes for real and lets them run one at a time
in the order of the trace.

    elixir _gla/runs/example_lost_update/replay.exs

```
alice: {:ok, :ok}
bob: {:ok, :ok}
counter: state 1
REPRODUCED
```

Both clients return `:ok`, as they do in the repaired program too. What
shows the bug is the counter: 1 after two increments. The verdict
compares what the script saw with the scenario's `replay:` entry
(`replay: [counter: {:state, 1}]` in `lost_update.exs`); a scenario
without one gets the report and `NO VERDICT`. The property itself is not
asked, so write there what only the bug gives. The exit status is 0 for
`REPRODUCED`, 1 for `NOT REPRODUCED`.

## The repair

`examples/counter/repaired.exs` is the same scenario with
`increment_atomically/1`:

    mix gla.check examples/counter/repaired.exs

```
PASS  (exhaustive for this scenario and these bounds)
terminal observations: 2
states: 38 generated, 22 distinct, depth 8
```

Read [What a result means](what_a_result_means.md) before relying on a pass.

## From a test

`GlaPlus.Check.run/1` takes the same map and returns a `%GlaPlus.Check{}`
with `kind`, `property`, `trace`, `terminals` and `assumptions`:

```elixir
result = GlaPlus.Check.run(scenario)
assert result.kind == :pass and result.exhaustive, GlaPlus.Check.format(result)
```

## Without a property file

The property above is five lines of TLA+. The same check with none:

```elixir
%{..., checks: [:one_outcome]}
```

says that the finished runs end in two different ways and shows a run
to the second. Or as an Elixir function, see
[Scenarios and properties](scenarios_and_properties.md#a-property-as-an-elixir-function):

```elixir
%{..., finally: [{MyProps, :nothing_lost}]}
```

## In your own project

GLA+ is not on Hex yet; a Hex release may follow. Add the tag of the
beta to `deps/0` in `mix.exs` as a git dependency and run `mix deps.get`.

```elixir
{:gla_plus,
 github: "lukaszsamson/gla_plus", tag: "v0.1.0-beta.3", only: [:dev, :test], runtime: false}
```

A scenario names the modules to check with `modules:`; they are read
from what the project and its dependencies have compiled, so nothing
is copied and nothing of the application is started:

```elixir
%{
  name: "checkout",
  modules: [MyApp.Pool, MyApp.Worker],
  servers: [pool: {MyApp.Pool, []}],
  clients: [
    callerA: {MyApp.Worker, :run, [{:pid, :pool}]},
    callerB: {MyApp.Worker, :run, [{:pid, :pool}]}
  ],
  checks: [:one_outcome]
}
```

- A module has to be compiled to a file with debug information (the
  default). One defined inside a test file or in IEx exists only in
  memory and cannot be read: put it under `lib/`, or `test/support`
  with `elixirc_paths`, or name its source file in `files:`.
- Relative paths in a scenario file (`files:`, `props:`, `refines:`)
  are looked for next to that file first, so `mix gla.check` works from
  any directory.
- In an umbrella, run `mix gla.check apps/my_app/gla/scenario.exs` from
  the root or `mix gla.check gla/scenario.exs` in the application; only
  the application that runs checks needs the dependency. A trace names
  each file by its path from where you are
  (`apps/other_app/lib/worker.ex:11`, or `../other_app/lib/worker.ex:11`).
  Runs are written to `_gla/` of the directory you run from.
- `replay.exs` puts the project's compiled code on the code path itself:
  `elixir _gla/runs/NAME/replay.exs`.
- A process name starts with a lower-case letter, has at least two
  characters, letters and digits only (`callerA`, not `caller_a`), and
  is not a word the model's own TLA+ uses (`first`, `to`, `self`, ...);
  the error says so.

## Code that cannot run in a model

The network, the clock, a database: replace the function with one
written for the model.

```elixir
stubs: %{{MyApp.Http, :get, 1} => {MyStubs, :get}}
```

The stub is ordinary Elixir with the same arity. It can say that
several things may happen, and the checker tries each:

```elixir
def get(_url), do: GlaPlus.Model.choose([{:ok, 200}, {:error, :timeout}])
```

Every stub is listed among the result's assumptions. The guide
[Stubs](stubs.md) has when one is needed and what it can cost;
[Distributed scenarios](distributed_scenarios.md) has the same kind of
walk-through for two nodes
(`examples/single_holder`).
