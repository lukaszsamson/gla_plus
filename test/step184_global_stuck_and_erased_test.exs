defmodule GlaPlus.Step184GlobalStuckAndErasedTest do
  @moduledoc """
  Two things that the name servers of `:global` do on three nodes when a
  session between two of them ends on one side only
  (test/fixtures/global_sessions.ex). A message `in_sync` ends the session
  of its receiver, and the sender is not told. After a cut the sender's
  locker can then wait for ever, with the lock. Without a cut, the answer
  of the ended session makes a name server forget the other node's names.
  The model had neither, and passed programs that fail on real nodes.

  What real name servers do is in docs/STEP41.md, step 184, and in
  test/support/probes/global/stuck_locker.exs and erased_name.exs.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns, only: [timeout: 1]

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(240_000)
  @fix Fix.GlobalSessions

  defp scenario(name, a, b, opts) do
    Map.merge(
      %{
        name: "global_sessions_" <> name,
        files: ["test/fixtures/global_sessions.ex"],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {@fix, a, [{:pid, :bob}, {:pid, :carol}]},
          bob: {@fix, b, [{:pid, :alice}, {:pid, :carol}]},
          carol: {@fix, :idle, [{:pid, :alice}, {:pid, :bob}]}
        ],
        connect_all: true,
        keep_alive: [:alice, :bob, :carol],
        clock: :quiet,
        bounds: %{max_int: 8001, max_timer_fires: 5},
        checks: []
      },
      Map.new(opts)
    )
  end

  defp texts(r), do: Enum.map(r.trace, & &1.text)

  # (the script could only show the run if it held one message of a session
  # that is over: it is refused at that step, or at one before it)
  defp not_replayed(r, scenario) do
    e = assert_raise ArgumentError, fn -> Replay.script(r, Scenario.new(scenario)) end
    assert Exception.message(e) =~ ~r/cannot replay this trace: step \d+: /
    Exception.message(e)
  end

  describe "a cut while a node joins" do
    # (The exhaustive check of this is large: see the notes of step 184.)
    test "register_name can hang on connected nodes" do
      s =
        scenario("stuck", :cuts_the_join, :idle,
          search: {:random, runs: 40_000, depth: 300, seed: 1}
        )

      r = Check.run(s)
      assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
      assert Enum.any?(texts(r), &(&1 =~ "which has ended its session")), Check.format(r)

      # (that cut is one that the script does not make)
      assert not_replayed(r, s) =~ "a third node takes part in that"
    end

    @tag :full
    test "control: without the cut the registration returns" do
      r = Check.run(scenario("stuck_control", :lets_it_join, :idle, []))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  describe "a program that does not use :global" do
    test "the result says what is left out after a cut" do
      says = fn r -> Enum.any?(r.assumptions, &(&1 =~ "no use of :global")) end
      s = scenario("no_global_cut", :only_cuts, :idle, [])
      r = Check.run(s)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert says.(r), inspect(r.assumptions)
      # (the model of a program that can use it leaves nothing out)
      refute says.(Check.run(scenario("control_global", :lets_it_join, :idle, [])))
    end
  end

  describe "a node joins two others at once" do
    test "it can miss a name for good" do
      s = scenario("erased", :joins_both, :owns, finally: [{@fix, :knows}])
      r = Check.run(s)

      assert r.kind == :counterexample and r.property == "Fix.GlobalSessions.knows/1",
             Check.format(r)

      assert Enum.any?(texts(r), &(&1 =~ "forget the names of its processes")), Check.format(r)

      # (nothing before that step is refused)
      assert not_replayed(r, s) =~ "a late message from :b makes the name server on :a forget"
    end

    @tag :full
    test "control: one after the other it learns the name" do
      s = scenario("erased_control", :joins_in_turn, :owns, finally: [{@fix, :knows}])
      r = Check.run(s)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end
end
