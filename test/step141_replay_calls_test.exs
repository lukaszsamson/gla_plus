defmodule GlaPlus.Step141ReplayCallsTest do
  @moduledoc """
  Replay the calls on two nodes.

  Set `GLA_REPLAY_RUNS` to run each script more than once.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  @file_ "test/fixtures/distributed_calls.ex"
  @fix Fix.DistributedCalls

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

  describe "controls" do
    test ":erpc: another program, another end, an answer before its request" do
      path = script(pair(:remote, :idle, {:right, :left, :left, false}))
      text = "def remote(bob), do: :erpc.call(node(bob),"
      dir = changed_program(path, @file_, text, String.replace(text, "node(bob)", "node()"))
      could_not(path, ~r//, dir)
      ends = "alice: {:ok, {:right, :left, :left, false}}"
      not_reproduced(change(path, "ends.exs", ends, String.replace(ends, "false", "true")))
      # the worker's DOWN arrives, and its request has not
      bad =
        swap(
          path,
          "order.exs",
          ~r/the erpc request reaches/,
          ~r/\[alice\] receives a down signal/
        )

      could_not(bad, ~r/cannot arrive|has not been started/)
    end

    test "multi_call: the nodes in another order, another end" do
      path = script(pair(:both, :serve, {[right: :right, left: :left], []}))
      text = "GenServer.multi_call([node(bob), node()], :worker, :where)"

      dir =
        changed_program(
          path,
          @file_,
          text,
          String.replace(text, "[node(bob), node()]", "[node(), node(bob)]")
        )

      could_not(path, ~r//, dir)
      ends = "alice: {:ok, {[right: :right, left: :left], []}}"
      not_reproduced(change(path, "ends.exs", ends, "alice: {:ok, {[right: :right], [:left]}}"))
    end
  end

  # :erpc reads the clock itself for a call with a time. The model has
  # :erpc as a part of its own, without that: the stub is for the
  # program's calls, and the script's copy of :erpc keeps the real clock.
  test "a stub of the clock is not put into the script's copy of :erpc" do
    fix = Fix.ReplayControls

    path =
      pair(:timed, :idle, {7, true})
      |> Map.merge(%{
        name: "replay_calls_timed",
        files: ["test/fixtures/replay_controls.ex"],
        bounds: %{max_int: 10_000, max_spawns: 2},
        clients: [alice: {fix, :timed, [{:pid, :bob}]}, bob: {fix, :idle, [{:pid, :alice}]}],
        finally: [{fix, :not_this, [:alice, {7, true}]}],
        stubs: %{{:erlang, :monotonic_time, 0} => {fix, :ticks}}
      })
      |> script()

    assert reproduced(path) =~ "alice: {:ok, {7, true}}"
  end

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
