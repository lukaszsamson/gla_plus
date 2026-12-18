defmodule GlaPlus.Step139ReplayStopTest do
  @moduledoc """
  The caller uses the real OTP stop. Replay controls the request,
  the acknowledgement and the DOWN on the connection separately.

  Set `GLA_REPLAY_RUNS` to run each script more than once.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  @file_ "test/fixtures/remote_stop.ex"
  @fix Fix.RemoteStop
  @runs String.to_integer(System.get_env("GLA_REPLAY_RUNS", "1"))

  defp pair(mod, left, right, law) do
    %{
      name: "replay_stop_#{left}_#{right}",
      files: [@file_],
      nodes: [left: [:alice], right: [:bob]],
      keep_alive: [:alice, :bob],
      clients: [alice: {mod, left, [{:pid, :bob}]}, bob: {mod, right, [{:pid, :alice}]}],
      finally: [law]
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
        {:by_pid, :serve, :ok},
        {:by_name, :serve, :ok},
        {:system, :serve, :ok},
        {:nobody, :idle, :noproc},
        {:lost, :cut, :after_reply},
        {:lost, :cut, :before_reply}
      ] do
    test "#{left} returns #{value}" do
      pair(@fix, unquote(left), unquote(right), {@fix, :not_this, [:alice, unquote(value)]})
      |> script()
      |> reproduced()
    end
  end

  defp tree(mode, caller \\ :stop) do
    alias Fix.RemoteStop.Tree

    law =
      case mode do
        :forward when caller == :drain ->
          {@fix, :not_this, [:alice, {[:job], [:job]}]}

        :forward ->
          GlaPlus.Laws.clean_handoff({Tree, :issued}, {Tree, :completed}, {Tree, :received})

        :brutal ->
          GlaPlus.Laws.clean_handoff({Tree, :accepted}, {Tree, :completed}, {Tree, :saved})

        mode when mode in [:serve, :named] ->
          {@fix, :not_this, [:alice, [:job]]}
      end

    pair(Tree, caller, mode, law)
    |> Map.merge(%{
      clock: :quiet,
      timer_budgets: %{idle: 0},
      bounds: %{max_mailbox: 6, min_int: -100, max_int: 5000, max_spawns: 3},
      expect_exit: if(mode == :brutal, do: [spawned3: :killed], else: [])
    })
    |> script()
  end

  test "the same connection carries the saved job before the supervisor DOWN" do
    assert_raise ArgumentError, ~r/sent before the DOWN .* over the same connection/, fn ->
      tree(:forward, :halt)
    end
  end

  test "draining before the halt delivers the job" do
    assert reproduced(tree(:forward, :drain)) =~ "alice: {:ok, {[:job], [:job]}}"
  end

  test "the worker hands the job to the sink during termination" do
    assert reproduced(tree(:serve)) =~ "bob: {:ok, [:job]}"
  end

  test "a registered supervisor uses the same shutdown order" do
    assert reproduced(tree(:named)) =~ "bob: {:ok, [:job]}"
  end

  test "brutal kill loses the job on the peers" do
    assert reproduced(tree(:brutal)) =~ "bob: {:ok, []}"
  end
end
