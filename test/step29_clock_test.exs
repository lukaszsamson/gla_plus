defmodule GlaPlus.Step29ClockTest do
  @moduledoc """
  The scenario option `clock: true`: time is a clock that jumps to the
  moment the next timer is due, timers fire in the order of their times,
  and `monotonic_time` reads the clock. Compared with runs on the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.Clock, Fix.Clock.Srv]}

  setup_all do
    Loader.compile_file("test/fixtures/clock.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "clock",
    files: ["test/fixtures/clock.ex"],
    bounds: %{max_mailbox: 4, min_int: -10, max_int: 6000, max_timer_fires: 2},
    clock: true
  }

  defp run(name, opts) do
    r =
      Check.run(
        @scenario
        |> Map.merge(%{
          name: "clock_#{name}",
          props: "scenarios/results_props.tla",
          observe: true
        })
        |> Map.merge(Map.new(opts))
      )

    results =
      for obs <- r.terminals || [] do
        case Value.get(obs, {:mv, "c1"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", _] -> :exit
        end
      end

    {r, Enum.sort(results)}
  end

  cases = [
    two_timers: [:early, :late],
    waited: true,
    time_left: true,
    absolute: true,
    deadline: {false, true}
  ]

  describe "clock: :quiet (code takes no time)" do
    for {fun, value} <- cases do
      @tag :full
      if fun in [:time_left, :two_timers], do: @tag(timing: :full)

      test "#{fun}" do
        fun = unquote(fun)
        value = unquote(Macro.escape(value))
        assert apply(Fix.Clock, fun, []) == value
        {r, results} = run("quiet_#{fun}", clients: [c1: {Fix.Clock, fun, []}], clock: :quiet)
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert results == [value]
      end
    end
  end

  @groups ModelBatch.calls(Keyword.keys(cases), [])

  defp timed(batches, fun) do
    {r, results} = ModelBatch.run(batches, @scenario, Fix.Clock, @groups[fun], fun)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    Enum.sort(results)
  end

  describe "clock: true (time may pass at any moment)" do
    for {fun, value} <- cases do
      @tag :full
      test "#{fun}: what the BEAM does is among the outcomes", %{batches: batches} do
        assert unquote(Macro.escape(value)) in timed(batches, unquote(fun))
      end
    end

    @tag :full
    test "a process can be late between two timers", %{batches: batches} do
      assert timed(batches, :two_timers) == [[:early, :late], [:late, :early]]
    end

    @tag :full
    test "what was measured is never less than the timer's time", %{batches: batches} do
      assert timed(batches, :waited) == [true]
      assert timed(batches, :absolute) == [true]
    end
  end

  test "without the clock two timers arrive in either order" do
    {r, results} = run("no_clock", clients: [c1: {Fix.Clock, :two_timers, []}], clock: false)
    assert r.kind == :pass, Check.format(r)
    assert results == [[:early, :late], [:late, :early]]
  end

  @tag :full
  @tag timing: :full
  test "an idle timeout and a timer: the one that is due first" do
    {:ok, srv} = GenServer.start(Fix.Clock.Srv, nil)
    assert Fix.Clock.idle_or_timer(srv) == [:idle, :timer]

    {r, results} =
      run("idle",
        servers: [s1: {Fix.Clock.Srv, nil}],
        clients: [c1: {Fix.Clock, :idle_or_timer, [{:pid, :s1}]}],
        timer_budgets: %{idle: 1},
        clock: :quiet
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:idle, :timer]]
  end

  test "a timer beyond the integer bound stops the run as inconclusive" do
    {r, _} =
      run("far",
        clients: [c1: {Fix.Clock, :two_timers, []}],
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 20, max_timer_fires: 2}
      )

    assert r.kind == :inconclusive, Check.format(r)
    assert r.reason =~ "clock bound exceeded"
  end

  describe "receive timeouts and call timeouts follow the clock (review round 5)" do
    @tag :full
    test "a timer that is due before a receive's `after`" do
      assert Fix.Clock.after_and_timer() == :message

      for clock <- [:quiet, true] do
        {r, results} =
          run("after_#{clock}", clients: [c1: {Fix.Clock, :after_and_timer, []}], clock: clock)

        assert r.kind == :pass, Check.format(r)
        # quiet: only what an idle machine does; otherwise the message can be late
        assert results == if(clock == :quiet, do: [:message], else: [:message, :timeout])
      end
    end

    test "an `after` that is due before the timer" do
      assert Fix.Clock.after_before_timer() == :timeout

      {r, results} =
        run("after_first", clients: [c1: {Fix.Clock, :after_before_timer, []}], clock: :quiet)

      assert r.kind == :pass, Check.format(r)
      assert results == [:timeout]
    end

    @tag :full
    test "a call with a long timeout that is answered in time" do
      {:ok, srv} = GenServer.start(Fix.Clock.Srv, nil)
      assert Fix.Clock.call_and_timer(srv) == :answered

      {r, results} =
        run("call_in_time",
          servers: [s1: {Fix.Clock.Srv, nil}],
          clients: [c1: {Fix.Clock, :call_and_timer, [{:pid, :s1}]}],
          clock: :quiet,
          bounds: %{
            max_mailbox: 4,
            min_int: -10,
            max_int: 6000,
            max_timer_fires: 2,
            max_call_timeouts: 1
          }
        )

      assert r.kind == :pass, Check.format(r)
      assert results == [:answered]
    end

    @tag :full
    test "a call with a short timeout that is not" do
      {:ok, srv} = GenServer.start(Fix.Clock.Srv, nil)
      assert Fix.Clock.call_times_out(srv) == :timeout

      {r, results} =
        run("call_late",
          servers: [s1: {Fix.Clock.Srv, nil}],
          clients: [c1: {Fix.Clock, :call_times_out, [{:pid, :s1}]}],
          clock: :quiet,
          bounds: %{
            max_mailbox: 4,
            min_int: -10,
            max_int: 6000,
            max_timer_fires: 2,
            max_call_timeouts: 1
          }
        )

      assert r.kind == :pass, Check.format(r)
      assert results == [:timeout]
    end
  end
end
