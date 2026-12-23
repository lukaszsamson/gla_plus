defmodule GlaPlus.Step2PingPongTest do
  @moduledoc """
  Step 2: callbacks that block in a nested call. Two servers that call
  each other deadlock; the repair hands over the reply token instead.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Scenario}

  @moduletag :tlc
  @moduletag timeout: 600_000

  defp buggy(extra),
    do: Map.merge(Map.from_struct(Scenario.load("scenarios/ping_pong.exs")), extra)

  test "buggy: wait-for cycle, found without a user property" do
    r = Check.run(buggy(%{invariants: [], props: nil, observe: false}))
    assert r.kind == :counterexample and r.property == "NoWaitCycle"

    last_two = r.trace |> Enum.take(-2) |> Enum.map(& &1.text) |> Enum.sort()

    assert last_two == [
             "handle_call(:start) from c1, calls pb with :ping",
             "handle_call(:start) from c2, calls pa with :ping"
           ]

    assert List.last(r.trace).loc == "test/fixtures/ping_pong.ex:9"
  end

  @tag :full
  test "buggy: without the cycle invariant, TLC's deadlock check finds the same state" do
    r = Check.run(buggy(%{name: "ping_pong_deadlock", skip_generic: ["NoWaitCycle"]}))
    assert r.kind == :counterexample and r.property == "Deadlock"
  end

  @tag :full
  test "buggy: an unrelated process that can still run does not hide the cycle" do
    scenario =
      buggy(%{
        name: "ping_pong_bystander",
        # the bystander is not a ping client, so the :pong property does not apply
        invariants: [],
        files: ["test/fixtures/ping_pong.ex", "test/fixtures/counter_fixed.ex"],
        servers: [
          pa: {Fix.Ping, {:pid, :pb}},
          pb: {Fix.Ping, {:pid, :pa}},
          tally: {Fix.CounterFixed, 0}
        ],
        clients: [
          c1: {Fix.PingClient, :start, [{:pid, :pa}]},
          c2: {Fix.PingClient, :start, [{:pid, :pb}]},
          c3: {Fix.CounterFixedClient, :increment, [{:pid, :tally}]}
        ]
      })

    r = Check.run(scenario)
    assert r.kind == :counterexample and r.property == "NoWaitCycle"
    # the bystander had not finished when the cycle was reported
    refute Enum.any?(r.trace, &(&1.proc == "c3" and &1.text =~ "returns"))
  end

  test "buggy: started one at a time there is no deadlock" do
    r =
      Check.run(
        buggy(%{name: "ping_pong_single", clients: [c1: {Fix.PingClient, :start, [{:pid, :pa}]}]})
      )

    assert r.kind == :pass
    assert GlaPlus.ModelCase.terminals(r) == ["(c1 :> :pong)"]
  end

  @tag :full
  test "a server that calls itself exits with calling_self" do
    scenario =
      buggy(%{
        name: "ping_self",
        servers: [pa: {Fix.Ping, {:pid, :pa}}],
        clients: [c1: {Fix.PingClient, :start, [{:pid, :pa}]}],
        invariants: []
      })

    r = Check.run(scenario)
    assert r.kind == :counterexample and r.property == "NoCrash"
    assert Check.format(r) =~ "EXITS with {:calling_self, {GenServer, :call, "
  end

  test "repaired: passes and every client is answered :pong" do
    r = Check.run(Scenario.load("scenarios/ping_pong_fixed.exs"))
    assert r.kind == :pass
    assert GlaPlus.ModelCase.terminals(r) == ["(c1 :> :pong @@ c2 :> :pong)"]
  end

  @tag :full
  test "a repair that only stops blocking, without doing the work, does not pass" do
    scenario =
      buggy(%{
        name: "ping_pong_lazy",
        files: ["test/fixtures/ping_pong_lazy.ex"],
        servers: [pa: {Fix.PingLazy, {:pid, :pb}}, pb: {Fix.PingLazy, {:pid, :pa}}],
        clients: [
          c1: {Fix.PingLazyClient, :start, [{:pid, :pa}]},
          c2: {Fix.PingLazyClient, :start, [{:pid, :pb}]}
        ]
      })

    r = Check.run(scenario)
    # no wait cycle between servers, but the clients wait forever
    assert r.kind == :counterexample and r.property == "Deadlock"
  end
end
