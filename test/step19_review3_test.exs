defmodule GlaPlus.Step19Review3Test do
  @moduledoc """
  Regression tests for the third review round: what a pass means when the
  timer budget runs out, gen_statem timeouts that are replaced or
  cancelled, replies sent one per step, receive inside a loop, and the
  normal exit of a client whose function returns.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.R3, Fix.R3.Ticker, Fix.R3.Zero, Fix.R3.Lamp, Fix.R3.Gate]}

  setup_all do
    Loader.compile_file("test/fixtures/review3.ex")
    :ok
  end

  defp run(name, opts) do
    Check.run(
      Map.merge(
        %{
          name: "r3_#{name}",
          files: ["test/fixtures/review3.ex"],
          bounds: %{max_mailbox: 4, min_int: 0, max_int: 50, max_timer_fires: 1},
          props: "scenarios/results_props.tla",
          observe: true
        },
        Map.new(opts)
      )
    )
  end

  defp results(r, clients) do
    for obs <- r.terminals do
      for c <- clients do
        case Value.get(obs, {:mv, "#{c}"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", _] -> :exit
        end
      end
    end
    |> Enum.sort()
  end

  describe "timer budget" do
    test "a run that waits for a timer beyond the budget is not a pass" do
      r = run("cut0", clients: [c1: {Fix.R3, :maybe_wait, []}], bounds: %{max_timer_fires: 0})
      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "timers never fire"
    end

    test "with the timer allowed to fire, the crash behind it is found" do
      r = run("cut1", clients: [c1: {Fix.R3, :maybe_wait, []}], bounds: %{max_timer_fires: 1})
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "NoCrash"
    end

    @tag :full
    test "a stuck process is not hidden by a periodic timer elsewhere" do
      r =
        run("masked",
          servers: [srv: {Fix.R3.Ticker, nil}],
          clients: [c1: {Fix.R3, :wait_forever, [{:pid, :srv}]}]
        )

      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "timer budget"
      assert r.reason =~ "still waiting"
    end

    test "a finished run with a timer still pending passes, marked as not exhaustive" do
      r =
        run("periodic",
          servers: [srv: {Fix.R3.Ticker, nil}],
          clients: [c1: {Fix.R3, :start_ticker, [{:pid, :srv}]}]
        )

      assert r.kind == :pass, Check.format(r)
      refute r.exhaustive
      assert Check.format(r) =~ "not exhaustive"
    end

    @tag :full
    test "a run without pending timers stays exhaustive" do
      r = run("quick", clients: [c1: {Fix.R3, :quick, []}])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  describe "gen_statem timeouts" do
    for kind <- [:state, :named, :positive] do
      if kind not in [:positive], do: @tag(:full)

      test "of two #{kind} timeouts in one action list only the last one counts" do
        r =
          run("zero_#{unquote(kind)}",
            statems: [fsm: {Fix.R3.Zero, unquote(kind)}],
            clients: [c1: {Fix.R3, :get, [{:pid, :fsm}]}]
          )

        assert r.kind == :pass, Check.format(r)
        assert [{:done, [:new]}] in results(r, [:c1])

        # the BEAM agrees
        {:ok, sm} = :gen_statem.start(Fix.R3.Zero, unquote(kind), [])
        Process.sleep(120)
        assert :gen_statem.call(sm, :get) == {:done, [:new]}
        :gen_statem.stop(sm)
      end
    end

    @tag :full
    test "a later :infinity cancels an earlier timeout of the same kind" do
      r =
        run("zero_cancelled",
          statems: [fsm: {Fix.R3.Zero, :cancelled}],
          clients: [c1: {Fix.R3, :get, [{:pid, :fsm}]}]
        )

      assert r.kind == :pass, Check.format(r)
      assert results(r, [:c1]) == [[{:waiting, []}]]
    end

    @tag :full
    test "a timeout that fired behind a queued message is dropped when that message cancels it" do
      r =
        run("lamp",
          statems: [fsm: {Fix.R3.Lamp, nil}],
          clients: [
            c1: {Fix.R3, :off, [{:pid, :fsm}]},
            c2: {Fix.R3, :get, [{:pid, :fsm}]}
          ]
        )

      assert r.kind == :pass, Check.format(r)
      got = r |> results([:c2]) |> List.flatten() |> Enum.uniq() |> Enum.sort()
      assert got == [{:off, []}, {:off, [:auto]}, {:on, []}]
    end
  end

  @tag :full
  test "several replies of one gen_statem callback are sent one at a time" do
    r =
      run("gate",
        statems: [fsm: {Fix.R3.Gate, nil}],
        clients: [
          c1: {Fix.R3, :enter_and_tell, [{:pid, :fsm}, {:pid, :c2}]},
          c2: {Fix.R3, :enter_and_listen, [{:pid, :fsm}]},
          c3: {Fix.R3, :open, [{:pid, :fsm}]}
        ],
        keep_alive: [:c2]
      )

    assert r.kind == :pass, Check.format(r)
    got = for [_, c2, _] <- results(r, [:c1, :c2, :c3]), uniq: true, do: c2
    # c1 can act on its reply before the gen_statem has sent c2's
    assert Enum.sort(got) == [:reply_first, :told_first]
  end

  test "a receive inside the closure of a loop" do
    r =
      run("gather",
        servers: [srv: {Fix.R3.Ticker, nil}],
        clients: [c1: {Fix.R3, :gather, [{:pid, :srv}]}]
      )

    assert r.kind == :pass, Check.format(r)
    assert results(r, [:c1]) == [[[1, 2]]]
  end

  describe "a client whose function returns" do
    @tag :full
    test "exits with reason normal: a monitor is told" do
      r =
        run("watch",
          clients: [c1: {Fix.R3, :watch, [{:pid, :c2}]}, c2: {Fix.R3, :quick, []}]
        )

      assert r.kind == :pass, Check.format(r)
      # :noproc when c2 was gone before the monitor was set
      assert results(r, [:c1]) == [[:noproc], [:normal]]
    end

    @tag :full
    test "kept alive on request: the monitor is never told" do
      r =
        run("watch_kept",
          clients: [c1: {Fix.R3, :watch, [{:pid, :c2}]}, c2: {Fix.R3, :quick, []}],
          keep_alive: [:c2]
        )

      assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
    end
  end
end
