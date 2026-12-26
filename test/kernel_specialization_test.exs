defmodule GlaPlus.KernelSpecializationTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Comparison, Fuzz}

  @moduletag :tlc
  @moduletag :full
  @moduletag timeout: 240_000

  @dispatch "GlaBehaviours == ~(Servers = {} /\\ Statems = {} /\\ StartMods = {} /\\ StartSmMods = {})"

  test "a missing hop gives the same deadlock with the callback steps enabled" do
    scenario = %{
      name: "dispatch_missing_hop",
      files: ["test/fixtures/three_nodes.ex"],
      nodes: [a: [:alice], b: [:bob], c: [:carol]],
      clients: [
        alice: {Fix.ThreeNodes, :ring_a, [{:pid, :bob}, {:pid, :carol}]},
        bob: {Fix.ThreeNodes, :ring_b, [{:pid, :alice}, {:pid, :carol}]},
        carol: {Fix.ThreeNodes, :idle, [{:pid, :alice}, {:pid, :bob}]}
      ],
      keep_alive: [:alice, :bob, :carol],
      checks: []
    }

    r = Check.run(scenario)
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)

    full =
      Fuzz.Race.with_kernel({"GlaBehaviours == TRUE", @dispatch}, fn -> Check.run(scenario) end)

    assert Comparison.facts(r) == Comparison.facts(full)
  end
end
