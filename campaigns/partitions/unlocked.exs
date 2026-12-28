# The single-resizer shortcut from routing.exs is unsound for two resizers.
alias GlaPlus.Scenario
Code.require_file("../signals.ex", __DIR__)
s = Scenario.load(Path.join(__DIR__, "compete.exs"))
stubs = Map.put(s.stubs, {Registry, :lock, 3}, {Campaign.Routing, :lock})
result = Campaign.Signals.check(%{s | name: "partition_unlocked", stubs: stubs}, "NoCrash")

if System.get_env("SIGNALS") == nil and System.get_env("LIST") == nil do
  true = Enum.any?(result.trace, &String.contains?(&1.text, "{:error, :running}"))
end
