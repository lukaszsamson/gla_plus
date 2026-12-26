# The single-resizer shortcut from routing.exs is unsound for two resizers.
alias GlaPlus.{Check, Scenario}
s = Scenario.load(Path.join(__DIR__, "compete.exs"))
stubs = Map.put(s.stubs, {Registry, :lock, 3}, {Campaign.Routing, :lock})
result = Check.run(%{s | name: "partition_unlocked", stubs: stubs})
IO.puts(Check.format(result))

unless result.kind == :counterexample and result.property == "NoCrash" and
         Enum.any?(result.trace, &String.contains?(&1.text, "{:error, :running}")),
       do: System.halt(1)
