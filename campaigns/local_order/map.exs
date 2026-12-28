# mix run campaigns/local_order/map.exs SCENARIO.exs ...: scenario files that
# are run with `mix gla.check` otherwise, through campaigns/signals.ex
Code.require_file("../signals.ex", __DIR__)
for file <- System.argv(), do: Campaign.Signals.check(GlaPlus.Scenario.load(file), :pass)
