defmodule GlaPlus.Step139ReplayStopTest do
  @moduledoc """
  The caller uses the real OTP stop. Replay controls the request,
  the acknowledgement and the DOWN on the connection separately.

  Set `GLA_REPLAY_RUNS` to run each script more than once.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  @file_ "test/fixtures/remote_stop.ex"
  @fix Fix.RemoteStop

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

  defp tree_scenario(mode, more) do
    pair(Fix.RemoteStop.Tree, :stop, mode, {@fix, :not_this, [:alice, [:job]]})
    |> Map.merge(%{
      clock: :quiet,
      timer_budgets: %{idle: 0},
      bounds: %{max_mailbox: 6, min_int: -100, max_int: 5000, max_spawns: 3}
    })
    |> Map.merge(Map.new(more))
  end

  describe "controls" do
    test "a remote stop: another program, another end, an order no connection has" do
      path = script(pair(@fix, :by_pid, :serve, {@fix, :not_this, [:alice, :ok]}))
      text = "({:ready, worker} -> GenServer.stop(worker, :shutdown))"
      dir = changed_program(path, @file_, text, String.replace(text, ":shutdown", ":normal"))
      could_not(path, ~r/alice, stop: .*:normal\], not .*:shutdown\]/, dir)
      not_reproduced(change(path, "ends.exs", "alice: {:ok, :ok}", "alice: {:ok, :no}"))
      # the DOWN of the server before the answer that was sent before it
      mail = {~r/\[alice\] receives a mail signal/, 2}
      bad = swap(path, "order.exs", mail, ~r/\[alice\] receives a down signal/)
      could_not(bad, ~r/cannot arrive: .* is ahead of it on the connection/)
    end

    test "the shutdown of a supervisor: a child that is killed, another end" do
      path = script(tree_scenario(:serve, []))
      text = "def serve(alice), do: tree(alice, 5000, self())"
      dir = changed_program(path, @file_, text, String.replace(text, "5000", ":brutal_kill"))
      could_not(path, ~r//, dir)
      not_reproduced(change(path, "ends.exs", "bob: {:ok, [:job]}", "bob: {:ok, []}"))
    end
  end

  # The model runs OTP's supervisor from its source, and replaces a
  # stubbed function there too: so does the script's copy of it.
  test "a stub of the timer that the supervisor starts for a child's shutdown" do
    scenario =
      tree_scenario(:serve,
        files: [@file_, "test/fixtures/replay_controls.ex"],
        stubs: %{{:erlang, :start_timer, 3} => {Fix.ReplayControls.Timer, :no_timer}}
      )

    scenario = Scenario.new(scenario)
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)

    assert Enum.any?(
             r.assumptions,
             &(&1 =~ ":erlang.start_timer/3 is replaced by the scenario's stub")
           )

    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario))
    out = reproduced(Path.expand(path))
    assert out =~ "Replaying with clock and timer stubs"
    assert out =~ "bob: {:ok, [:job]}"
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
