defmodule GlaPlus.ReplayDeadlinesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}

  @moduletag :tlc
  @moduletag :full
  @moduletag timeout: 180_000

  defp refused(op, args, bob, expected) do
    scenario =
      Scenario.new(%{
        name: "replay_deadline_#{op}",
        files: ["test/fixtures/replay_deadlines.ex"],
        clock: :quiet,
        bounds: %{max_int: 2000, max_spawns: 1, max_call_timeouts: 1},
        nodes: [left: [:alice], right: [:bob]],
        clients: [alice: {Fix.Deadlines, op, args}, bob: {Fix.Deadlines, bob, [{:pid, :alice}]}],
        keep_alive: [:alice, :bob],
        expect_exit: if(op == :start, do: [spawned1: :killed], else: []),
        finally: [{Fix.Deadlines, :timely, [expected]}]
      })

    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)

    assert_raise ArgumentError, ~r/cannot replay this trace.*time/, fn ->
      Replay.script(r, scenario)
    end
  end

  test "holding init before receive cannot be used to confirm a start timeout" do
    refused(:start, [1000], :idle, {:error, :timeout})
    assert {:ok, pid} = GenServer.start(Fix.Deadlines, :fast, timeout: 1000)
    GenServer.stop(pid)
  end

  test "holding a server cannot be used to confirm a remote stop timeout" do
    refused(:stop, [{:pid, :bob}, 1000], :serve, :timeout)
  end
end
