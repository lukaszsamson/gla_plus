defmodule GlaPlus.Step176ReplayTimersTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(300_000)
  @file_ "test/fixtures/replay_timers.ex"

  setup_all :start_searches

  defp counterexample(fun, ms, value, {bob, args} \\ {:ponger, []}) do
    scenario =
      Scenario.new(%{
        name: "timers176_#{fun}_#{ms}",
        files: [@file_],
        clock: :quiet,
        bounds: %{max_int: 2001, max_timer_fires: 2},
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.ReplayTimers, fun, [{:pid, :bob}, ms]},
          bob: {Fix.ReplayTimers, bob, [{:pid, :alice} | args]}
        ],
        keep_alive: [:alice, :bob],
        finally: [{Fix.ReplayTimers, :not_result, [value]}]
      })

    replay_case(__MODULE__, scenario)
  end

  defp script(fun, ms, value, bob \\ {:ponger, []}) do
    {r, scenario} = counterexample(fun, ms, value, bob)
    path = Path.expand(Path.join(r.dir, "replay.exs"))
    File.write!(path, Replay.script(r, scenario))
    path
  end

  @tick ~r/time passes/
  @fires ~r/\] timer:, receives/
  @takes ~r/receive takes \{:timeout/

  test "a short timer with steps before it fires gets no script" do
    {r, scenario} = counterexample(:race, 30, :pong)

    assert_raise ArgumentError,
                 ~r/step 1: a timer of 30 ms with \d+ steps before it fires is not replayed: the real timer may fire first; use a delay of at least 1000 ms or a stub/,
                 fn -> Replay.script(r, scenario) end
  end

  @tag :full
  test "a timer that is still running when the reply is taken" do
    path = script(:race, 1000, :pong)
    assert reproduced(path) =~ "alice: {:ok, :pong}"

    # the machine is too slow for it (here: the real one is shorter)
    short =
      path
      |> change("short_0.exs", "{:pid, :bob}, 1000]", "{:pid, :bob}, 1]")
      |> change_step("short.exs", ~r/start_timer/, "value: [1000,", "value: [1,")

    could_not(short, ~r/the machine was too slow for this timer/)
  end

  @tag :full
  test "two timers: one is cancelled, one fires, and a round trip after both" do
    path = script(:two, 1000, :done)
    assert reproduced(path) =~ "alice: {:ok, :done}"

    # a step is missing, or in another place
    could_not(drop(path, "no_fire.exs", @fires), ~r/has fired by now/)
    could_not(drop(path, "no_tick.exs", @tick), ~r/its time has not passed in the trace/)

    could_not(
      move_before(path, "fire_first.exs", @fires, ~r/\[alice\] waits in receive/),
      ~r/its time has not passed in the trace/
    )

    # the script itself is wrong: a verdict is the last line all the same
    could_not(
      move_before(path, "unborn.exs", @fires, ~r/start_timer/),
      ~r/there is no timer of step \d+/
    )

    could_not(
      change_step(path, "other.exs", @fires, "timer: 2", "timer: 7"),
      ~r/there is no timer of step 7/
    )
  end

  # (OTP 29 stops the timers of a process that is suspended, OTP 28 does
  # not: a process with a timer is not suspended by the script)
  test "a timer fires while its process waits in a call to another node" do
    path = script(:call_over, 1000, :held, {:holds, [2000]})
    assert reproduced(path) =~ "alice: {:ok, :held}"
  end

  @tag :full
  test "a timer's steps moved, dropped or changed" do
    path = script(:two, 1000, :done)
    wait = ~r/\[alice\] waits in receive/

    both =
      path
      |> move_before("both_0.exs", @tick, wait)
      |> move_before("both.exs", @fires, wait)

    could_not(both, ~r/alice waits with 1 timeouts in its mailbox, not 0/)

    could_not(drop(path, "no_cancel.exs", ~r/cancel_timer/), ~r/step \d+/)

    could_not(
      change_step(path, "cancel_false.exs", ~r/cancel_timer/, "answer: 1000", "answer: false"),
      ~r/alice, timer cancelled/
    )

    could_not(
      change_step(path, "cancel_other.exs", ~r/cancel_timer/, "timer: 1", "timer: 2"),
      ~r/cancelled a different timer/
    )

    could_not(
      change_step(
        path,
        "message.exs",
        @takes,
        "{:timeout, :\"$ref\", :two}",
        "{:timeout, :\"$ref\", :one}"
      ),
      ~r/the mailbox of alice .*The timer fired with another message at step \d+/
    )
  end

  @tag :full
  test "a cancel, and a look into the mailbox, after a round trip" do
    assert reproduced(script(:late_cancel, 1000, true)) =~ "alice: {:ok, true}"
    assert reproduced(script(:peek, 1000, :early)) =~ "alice: {:ok, :early}"

    for {fun, value} <- [late_cancel: true, peek: :early] do
      {r, scenario} = counterexample(fun, 999, value)
      assert_raise ArgumentError, ~r/a timer of 999 ms/, fn -> Replay.script(r, scenario) end
    end
  end

  @tag :full
  test "an error of the script itself ends with a verdict" do
    path = script(:race, 1000, :pong)
    # (run where the scenario's file is not to be found)
    could_not(path, ~r/^COULD NOT REPLAY: the script itself failed: /, System.tmp_dir!())
  end
end
