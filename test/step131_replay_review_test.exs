defmodule GlaPlus.Step131ReplayReviewTest do
  @moduledoc """
  Step 131: what a review of the replay on real nodes found. The script
  asks the nodes for the law that the counterexample is of (and not for
  another one of the same function), with the `finished` that the model's
  state has; it says what a run has shown (`REPRODUCED` only where the
  property itself was asked of the nodes, else `OUTCOME MATCHED`); and a
  step in code without stops gets no script, with `modules:` too.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  @file_ "test/fixtures/replay_nodes.ex"
  @fix Fix.ReplayNodes

  defp pair(name, alice, bob, more) do
    Map.merge(
      %{
        name: "replay_review_#{name}",
        files: [@file_],
        nodes: [left: [:alice], right: [:bob]],
        keep_alive: [:alice, :bob],
        clients: [alice: {@fix, alice, [{:pid, :bob}]}, bob: {@fix, bob, [{:pid, :alice}]}]
      },
      Map.new(more)
    )
  end

  defp counterexample(scenario) do
    scenario = Scenario.new(scenario)
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    {r, scenario}
  end

  defp run({r, scenario}) do
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario))
    {out, status} = GlaPlus.ReplayRuns.elixir(path)
    {status, GlaPlus.ReplayRuns.last(out), out}
  end

  # compiled code for `modules:`
  setup_all do
    dir = Path.expand("_gla/step131_ebin")
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    {_, 0} = System.cmd("elixirc", ["-o", dir, "test/fixtures/replay_far.ex"])
    {:ok, far: [modules: [Fix.ReplayFar], ebin: [dir]]}
  end

  describe "the law that is asked of the nodes" do
    @tag :full
    test "is the one of the counterexample: two laws of one function" do
      laws = [{@fix, :not_this, [:alice, :never]}, {@fix, :not_this, [:alice, :lost]}]
      {r, scenario} = counterexample(pair("second", :sends_cuts, :got_first, finally: laws))

      assert %{kind: :finally, index: 2, module: @fix, function: :not_this, args: [:alice, :lost]} =
               r.violated

      assert r.violated.finished
      # (the name is that of both)
      assert r.property == "Fix.ReplayNodes.not_this/3"
      assert {0, "REPRODUCED", out} = run({r, scenario})

      assert out =~
               "Fix.ReplayNodes.not_this/3 is false for what the nodes have; it was given [:alice, :lost]"
    end

    @tag :full
    test "has the model's `finished`: an invariant that is false where a run has ended" do
      laws = [{@fix, :not_at_end, [:alice, :lost]}]
      {r, scenario} = counterexample(pair("at_end", :sends_cuts, :got_first, invariants: laws))
      assert %{kind: :always, index: 1, finished: true} = r.violated
      assert r.reason =~ "in a state that is reached"
      assert {0, "REPRODUCED", _} = run({r, scenario})

      # where the model has not said it, or the result not which law it
      # is, the function is not called (and not with a guess)
      unknown = %{r | violated: %{r.violated | finished: nil}}
      assert {0, "OUTCOME MATCHED", out} = run({unknown, scenario})
      assert out =~ "not_at_end/3 was not asked of the nodes: the model has not said whether"
      refute out =~ "for what the nodes have"

      assert {0, "OUTCOME MATCHED", out} = run({%{r | violated: nil}, scenario})
      assert out =~ "not_at_end/3 was not asked of the nodes: the result does not say which"
    end

    @tag :full
    test "... and one that is false before the end" do
      laws = [{@fix, :not_before_end, [:alice, :lost]}]
      {r, scenario} = counterexample(pair("before", :sends_cuts, :got_first, invariants: laws))
      assert %{kind: :always, finished: false} = r.violated
      assert {0, "REPRODUCED", _} = run({r, scenario})
    end
  end

  describe "what a run has shown" do
    test "one_outcome is about two runs: the outcome matched, and no more is said" do
      {r, scenario} =
        counterexample(pair("outcomes", :sends_cuts, :got_first, checks: [:one_outcome]))

      assert r.violated == %{kind: :one_outcome}
      assert {0, "OUTCOME MATCHED", out} = run({r, scenario})
      assert out =~ "TRACE MATCHED: "
      assert out =~ "OUTCOME MATCHED: the processes end as in the last state of the model"
      assert out =~ "one_outcome was not asked of the nodes: it needs two runs"
      refute out =~ "REPRODUCED"
    end

    @tag :full
    test "a check by name is not asked of the nodes" do
      {r, scenario} =
        counterexample(pair("stray", :sends_name, :takes_name, checks: [:no_stray_messages]))

      assert r.violated == %{kind: :check, name: :no_stray_messages}
      assert {0, "OUTCOME MATCHED", out} = run({r, scenario})
      assert out =~ "no_stray_messages was not asked of the nodes"
      refute out =~ "REPRODUCED"
    end
  end

  describe "modules:" do
    @lost [finally: [{Fix.ReplayNodes, :not_this, [:alice, :lost]}]]

    @tag :full
    test "a step in a module that is named is replayed", %{far: far} do
      clients = [clients: [alice: {Fix.ReplayFar, :sends_cuts, [{:pid, :bob}]}]]
      scenario = pair("far", :sends_cuts, :got_first, @lost ++ far)
      scenario = Map.update!(scenario, :clients, &Keyword.merge(&1, clients[:clients]))
      {r, scenario} = counterexample(scenario)
      assert Enum.any?(r.trace, &(to_string(&1.loc) =~ "replay_far.ex"))
      assert {0, "REPRODUCED", _} = run({r, scenario})
    end

    test "a step in code that is not named gets no script", %{far: far} do
      reason =
        ~r/cannot replay this trace: step \d+: .*the code is in \S*task\.ex, where the script has no stops/

      # without modules: and with them
      for {name, more} <- [{"task", @lost}, {"task_far", @lost ++ far}] do
        {r, scenario} = counterexample(pair(name, :tasks_cuts, :got_first, more))
        assert_raise ArgumentError, reason, fn -> Replay.script(r, scenario) end
      end
    end
  end
end
