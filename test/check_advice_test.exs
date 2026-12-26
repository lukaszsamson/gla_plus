defmodule GlaPlus.CheckAdviceTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias GlaPlus.{Check, CheckAdvice, Scenario}

  @scenario Scenario.new(%{
              name: "advice",
              clients: [alice: {Fix.PendingTimer, :run, []}],
              bounds: %{min_int: -3, max_int: 17, max_mailbox: 6}
            })

  test "a scenario bound and a limit of the representation have different remedies" do
    for {reason, text} <- [
          {"mailbox bound exceeded at alice", "max_mailbox (currently 6)"},
          {"clock bound exceeded at alice", "max_int (currently 17)"},
          {"integer bound exceeded inside a guard", "min_int (-3)"},
          {"the integer 4294967295 exceeds TLC's range", "cannot represent it"},
          {"alice starts a process and all 3 spare processes (max_spawns) are used",
           "max_spawns (currently 3)"},
          {"TLC did not finish within 10 s", "Increase --timeout"}
        ] do
      assert [hint] = CheckAdvice.hints(%Check{kind: :inconclusive, reason: reason}, @scenario)
      assert hint =~ text
    end
  end

  test "limits can coincide and a user-supplied property name is never a limit" do
    result = %Check{
      kind: :no_violation_found,
      search: {:random, runs: 1, depth: 5},
      limits: [
        "the budget of call timeouts (max_call_timeouts: 0) was used up while a call with a timeout was waiting",
        "several uses of shared tables ran as one step"
      ]
    }

    assert [calls, ets, random] = CheckAdvice.hints(result, @scenario)
    assert calls =~ "max_call_timeouts: 1"
    assert ets =~ "ETS"
    assert random =~ "--random"

    for kind <- [:pass, :counterexample, :unsupported] do
      assert CheckAdvice.hints(
               %Check{kind: kind, reason: "clock bound exceeded at alice"},
               @scenario
             ) == []
    end
  end

  @tag :full
  @tag :tlc
  test "--explain adds a suggestion and preserves the strict status" do
    out =
      capture_io(fn ->
        assert catch_exit(
                 Mix.Tasks.Gla.Check.run([
                   "test/fixtures/pending_timer.exs",
                   "--explain",
                   "--exhaustive"
                 ])
               ) == {:shutdown, 2}
      end)

    assert out =~ "max_timer_fires: 0"
    assert out =~ "max_timer_fires: 1"
    assert out =~ "this pass is not exhaustive"
  end
end
