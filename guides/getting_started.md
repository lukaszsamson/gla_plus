# Getting started

GLA+ checks how processes interact. You give it ordinary Elixir modules
and a small scenario (which processes exist and what the clients do); it
translates the code to TLA+ and lets the TLC model checker try every
order in which the processes can take their steps.

This walks through the example in `examples/counter`: a lost update, the
schedule that produces it, the same schedule on the BEAM, and the repair.

## What you need

- Elixir and Erlang/OTP (developed on Elixir 1.21-dev and OTP 28).
- A JDK, version 11 or newer. `GLA_JAVA` names the `java` to use;
  otherwise Homebrew's OpenJDK and the `java` on the path are tried.
- Nothing else. On first use `tla2tools.jar` (TLC 1.7.4) is downloaded
  into the user's cache directory and installed only if its SHA-256 is
  the pinned one. `GLA_TLA2TOOLS` names a jar of your own.

Runs are written under `_gla/` in the directory you run from; add it to
`.gitignore`.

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
  files: ["examples/counter/counter.ex"],
  servers: [counter: {Example.Counter, 0}],
  clients: [
    alice: {Example.Client, :increment, [{:pid, :counter}]},
    bob: {Example.Client, :increment, [{:pid, :counter}]}
  ],
  bounds: %{max_int: 2},
  props: "examples/counter/counter_props.tla",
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

    mix gla.check examples/counter/lost_update.exs --replay

```
COUNTEREXAMPLE  NoLostIncrement
    1 [counter] returns {:ok, 0}    (examples/counter/counter.ex:6)
    2 [alice  ] calls counter with :read    (examples/counter/counter.ex:15)
    3 [counter] handle_call(:read) from alice, returns {:reply, 0, 0}
    4 [bob    ] calls counter with :read
    5 [counter] handle_call(:read) from bob, returns {:reply, 0, 0}
    6 [alice  ] got reply 0, calls counter with {:write, 1}
    ...
terminal observations: 1, 2
states: 87 generated, 60 distinct, depth 12
```

Both clients read 0 and both write 1. The terminal observations say the
counter ends at 1 in some runs and at 2 in others.

## The same schedule on the BEAM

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
without one gets the report and `NO VERDICT`. The exit status is 0 for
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

Read "What a result means" before relying on a pass.

## From a test

`GlaPlus.Check.run/1` takes the same map and returns a `%GlaPlus.Check{}`
with `kind`, `property`, `trace`, `terminals` and `assumptions`:

```elixir
result = GlaPlus.Check.run(scenario)
assert result.kind == :pass and result.exhaustive, GlaPlus.Check.format(result)
```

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

Every stub is listed among the result's assumptions.
