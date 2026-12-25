alias Campaign.{Admission, Failures, Grouped}
alias GlaPlus.{Check, Scenario}

grouped = Scenario.load(Path.join(__DIR__, "grouped.exs"))
failures = Scenario.load(Path.join(__DIR__, "failures.exs"))
interrupt = Scenario.load(Path.join(__DIR__, "interrupt.exs"))

# With one slot JobA must fail before any other test starts.
one = %{
  failures
  | name: "ex_unit_one_slot",
    clients: [c1: {Failures, :run, [1, 1]}],
    finally: [{Failures, :limited, [1]}],
    cover_finally: []
}

result = Check.run(one)
IO.puts(Check.format(result))
unless result.kind == :pass and result.exhaustive, do: System.halt(1)

# Separate the two group members, allow two failures, or lose the quit event.
split = %{grouped | clients: [c1: {Grouped, :run, [:other]}]}
two = %{failures | clients: [c1: {Failures, :run, [2, 2]}]}
missed = put_in(interrupt.stubs[{ExUnit.EventManager, :sigquit, 2}], {Admission, :ignore})

for {scenario, property, witness} <- [
      {split, "Campaign.Grouped.exclusive/1", "returns :same_group"},
      {two, "Campaign.Failures.limited/2", "returns {[JobA, JobB], ["},
      {missed, "NoCrash", "{:badmatch, :stopped}"}
    ] do
  result = Check.run(%{scenario | name: scenario.name <> "_control", cover_finally: []})
  IO.puts(Check.format(result))

  unless result.kind == :counterexample and result.property == property and
           String.contains?(List.last(result.trace).text, witness),
         do: System.halt(1)
end
