defmodule GlaPlus do
  @moduledoc """
  Model checks how Elixir/OTP processes interact.

  GLA+ reads the Core Erlang of ordinary, unmodified modules from their
  debug info, translates it to TLA+ on top of a hand-written runtime
  (mailboxes, the GenServer and gen_statem loops, links, monitors,
  timers, nodes), and lets the TLC model checker explore every order in
  which the processes of a small scenario can take their steps. A
  scenario can place its processes on two or three nodes whose links go
  and come, and nodes that stop and start again.

  A pass is a bounded check of one scenario under the assumptions the
  result lists, not a proof.

  ## A scenario

  A scenario is plain data. This one is `examples/counter`: a counter
  server and two clients that each read the value and write it back
  plus one.

      scenario = %{
        name: "example_lost_update",
        files: ["examples/counter/counter.ex"],
        servers: [counter: {Example.Counter, 0}],
        clients: [
          alice: {Example.Client, :increment, [{:pid, :counter}]},
          bob: {Example.Client, :increment, [{:pid, :counter}]}
        ],
        bounds: %{max_int: 2},
        checks: [:one_outcome]
      }

      result = GlaPlus.Check.run(scenario)
      result.kind
      #=> :counterexample
      IO.puts(GlaPlus.Check.format(result))

  The check `:one_outcome` says that finished runs end in more than one
  way; the trace is a run in which both clients read 0 and the counter
  ends at 1. The same from the command line, with the scenario in a
  file:

      mix gla.check examples/counter/lost_update.exs

  ## Results

  `GlaPlus.Check.run/1` returns a `GlaPlus.Check` struct whose `kind` is
  one of:

    * `:counterexample` - a schedule that violates a property, with its
      trace;
    * `:pass` - every explored schedule satisfies the properties and at
      least one run finishes; `exhaustive` says whether the exploration
      was cut short (a timer budget, for example);
    * `:unsupported` - a run reached code or a library feature the model
      does not have; nothing is said about the program;
    * `:inconclusive` - a bound or a time limit was exceeded, or no run
      finishes, so a pass would have been vacuous;
    * `:no_violation_found` - a random search (`search: {:random, ...}`)
      made its runs and none violated a property; nothing is said about
      the runs it did not make, so it is not a pass;
    * `:not_covered` - it would have been a pass, but an entry of
      `cover:` or `cover_finally:` (what the runs must reach: a retry, a
      partition) was reached by no run; not a pass.

  ## Where to go next

    * The guides: [Getting started](getting_started.md),
      [Scenarios and properties](scenarios_and_properties.md),
      [Distributed scenarios](distributed_scenarios.md),
      [Stubs](stubs.md) and
      [What a result means](what_a_result_means.md).
    * `GlaPlus.Check` - running a scenario and formatting its result.
    * `GlaPlus.Scenario` - the keys of a scenario.
    * `GlaPlus.Laws` - scenarios and properties a library ships for its
      users' code.
    * `GlaPlus.Model` - `choose/1`, a choice the checker explores.
    * `GlaPlus.Node` - stopping and starting a node of a scenario.
    * `Mix.Tasks.Gla.Check` - `mix gla.check`.
  """
end
