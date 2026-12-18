defmodule GlaPlus.Step141ReplayCallsTest do
  @moduledoc """
  Replay the calls on two nodes.

  Set `GLA_REPLAY_RUNS` to run each script more than once.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  @file_ "test/fixtures/distributed_calls.ex"
  @fix Fix.DistributedCalls
  @runs String.to_integer(System.get_env("GLA_REPLAY_RUNS", "1"))

  defp pair(left, right, value) do
    %{
      name: "replay_calls_#{left}_#{right}",
      clock: :quiet,
      auto_connect: left != :apart,
      bounds: %{max_int: 100, max_spawns: if(left in [:both, :barrier, :twice], do: 2, else: 1)},
      files: [@file_],
      nodes: [left: [:alice], right: [:bob]],
      keep_alive: [:alice, :bob],
      clients: [alice: {@fix, left, [{:pid, :bob}]}, bob: {@fix, right, [{:pid, :alice}]}],
      finally: [{@fix, :not_this, [:alice, value]}]
    }
  end

  defp script(scenario) do
    scenario = Scenario.new(scenario)
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario))
    Path.expand(path)
  end

  defp reproduced(path) do
    for _ <- 1..@runs do
      {out, status} = System.cmd("elixir", [path], stderr_to_stdout: true)
      assert {status, last(out)} == {0, "REPRODUCED"}, out
      out
    end
    |> hd()
  end

  defp last(out), do: out |> String.split("\n", trim: true) |> List.last()

  for {left, right, value} <- [
        {:twice, :idle, true},
        {:local_worker, :idle, false},
        {:apart, :idle, :noconnection},
        {:stopped, :park, :noconnection},
        {:barrier, :serve, {[left: false, right: true], []}},
        {:cut, :idle, :noconnection},
        {:remote, :idle, {:right, :left, :left, false}},
        {:both, :serve, {[right: :right, left: :left], []}},
        {:missing, :idle, {[], [:right]}},
        {:partial, :serve, {[right: :right], [:left]}},
        {:cast, :idle, :right},
        {:mixed, :idle, [throw: :no, ok: :yes]},
        {:async_request, :idle, :right},
        {:raised, :idle, :broken},
        {:checked, :idle, {:response, {:right, :left, :left, false}}}
      ] do
    test "#{left} on two nodes" do
      pair(unquote(left), unquote(right), unquote(Macro.escape(value)))
      |> script()
      |> reproduced()
    end
  end
end
