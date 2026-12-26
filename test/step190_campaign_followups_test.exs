defmodule GlaPlus.Step190CampaignFollowupsTest do
  @moduledoc """
  Step 190: what the campaign on `Task.async_stream`
  (campaigns/task_stream) left to do. A vacuous result says that an exit
  missing from `expect_exit:` can be why; the reason of a failed law with
  arguments shows the view beside them; the written model of the stream
  loses the reason of a task that ends early where the running Elixir does.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 120_000

  @file_ "test/fixtures/campaign_followups.ex"
  @fix Fix.CampaignFollowups

  defp run(name, more) do
    Check.run(Map.merge(%{name: "step190_#{name}", files: [@file_]}, Map.new(more)))
  end

  describe "a vacuous result" do
    test "names expect_exit: when a process may have ended with an exit it does not list" do
      scenario = [clients: [c1: {@fix, :kills_child, []}], allow_crash: true]
      r = run("unnamed", scenario)
      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "vacuous: no run reaches a successful terminal state"
      assert r.reason =~ "only when expect_exit: names them"
      assert r.reason =~ "also with allow_crash: true"

      # ... and doing what it says makes it a pass
      r = run("named", [expect_exit: [spawned1: :killed]] ++ scenario)
      assert r.kind == :pass, Check.format(r)
    end

    test "says it of clients alone where NoCrash has seen every other exit" do
      scenario = [clients: [c1: {@fix, :ends, [:normal]}]]
      r = run("client", scenario)
      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "A client that ends with an exit (:normal too)"
      refute r.reason =~ "allow_crash"

      r = run("client_named", [expect_exit: [c1: :normal]] ++ scenario)
      assert r.kind == :pass, Check.format(r)
    end

    test "does not when no run ended" do
      r =
        run("endless",
          clients: [c1: {@fix, :forever, []}],
          allow_crash: true,
          checks: [:one_outcome]
        )

      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "vacuous"
      refute r.reason =~ "expect_exit"
    end
  end

  describe "the reason of a failed law with arguments" do
    test "shows the results and the states the view had" do
      r =
        run("law",
          servers: [srv: {Fix.CampaignFollowups.Server, 7}],
          clients: [c1: {@fix, :ask, [{:pid, :srv}]}, c2: {@fix, :ends, [:boom]}],
          expect_exit: [c2: :boom],
          finally: [{@fix, :result_in, [:c1, [{:ok, 8}]]}]
        )

      assert r.kind == :counterexample, Check.format(r)

      assert r.reason ==
               "the function is false for a run that has ended; it was given [:c1, [ok: 8]]; " <>
                 "the view had result: %{c1: {:ok, 7}, c2: {:exit, :boom}}, state: %{srv: 7}"
    end

    test "says which client is still running, for an invariant" do
      clients = [c1: {@fix, :ask, [{:pid, :c2}]}, c2: {@fix, :ends, [:boom]}]
      law = fn allowed -> [{@fix, :result_in, [:c2, allowed]}] end

      r = run("running", clients: clients, allow_crash: true, invariants: law.([:running]))
      assert r.kind == :counterexample, Check.format(r)

      assert String.ends_with?(
               r.reason,
               "it was given [:c2, [:running]]; the view had result: %{c1: :running, c2: {:exit, :boom}}"
             )

      # (false at once: the result has no state to show)
      r = run("at_once", clients: clients, allow_crash: true, invariants: law.([]))
      assert r.kind == :counterexample, Check.format(r)
      assert String.ends_with?(r.reason, "it was given [:c2, []]")
    end
  end

  # campaigns/task_stream/beam/crash_reason_lost.exs shows :noproc on the
  # BEAM with 1.19 and 1.20, and never with 1.21.
  test "a linked task of a stream that ends early: :noproc before Elixir 1.21" do
    r =
      run("stream",
        clients: [c1: {@fix, :stream_crash, []}],
        keep_alive: [:c1],
        expect_exit: [spawned2: :boom],
        async_signals: true,
        observe: {@fix, :result_of, [:c1]},
        clock: :quiet,
        bounds: %{max_mailbox: 8, max_int: 5000, max_spawns: 2}
      )

    assert r.kind == :pass, Check.format(r)

    lost = if Version.match?(System.version(), ">= 1.21.0-dev"), do: [], else: [exit: :noproc]
    assert Enum.sort(r.terminals) == Enum.sort(for(e <- [exit: :boom] ++ lost, do: {:ok, [e]}))
  end
end
