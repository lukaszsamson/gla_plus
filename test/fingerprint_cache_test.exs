defmodule GlaPlus.FingerprintCacheTest do
  use ExUnit.Case, async: false

  alias GlaPlus.{Check, Comparison, Scenario}

  @moduletag :tlc
  @moduletag :full
  @moduletag timeout: 180_000

  test "cached fingerprints keep the lost update, its trace and all terminal values" do
    old = for key <- ["GLA_FAST_FP", "GLA_JAVA_OPTS"], do: {key, System.get_env(key)}

    on_exit(fn ->
      for {key, value} <- old do
        if value, do: System.put_env(key, value), else: System.delete_env(key)
      end
    end)

    System.delete_env("GLA_FAST_FP")
    scenario = Scenario.load("scenarios/two_increments.exs")
    stock = Check.run(scenario)
    assert stock.kind == :counterexample and stock.property == "NoLostIncrement"

    System.put_env("GLA_FAST_FP", "1")
    # Enable the Java assertion comparing every cached fingerprint to TLC's.
    System.put_env("GLA_JAVA_OPTS", System.get_env("GLA_JAVA_OPTS", "") <> " -ea:MC")
    cached = Check.run(scenario)
    assert Comparison.facts(cached) == Comparison.facts(stock)
    assert File.read!(Path.join(cached.dir, "MC.out")) =~ "Loading GlaCached operator override"
  end
end
