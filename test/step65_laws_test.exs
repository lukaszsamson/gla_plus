defmodule GlaPlus.Step65LawsTest do
  @moduledoc """
  Properties without TLA+: Elixir functions of a view of the model
  (`invariants: [{Mod, :fun}]`, `finally:`, `observe: {Mod, :fun}`), and
  generic checks asked for by name (`checks:`).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check
  alias Fix.Laws.{Client, Counter, Props}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  defp counter(name, fun, opts, check_opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "laws_#{name}",
          files: ["test/fixtures/laws.ex"],
          servers: [counter: {Counter, 0}],
          clients: [
            alice: {Client, fun, [{:pid, :counter}]},
            bob: {Client, fun, [{:pid, :counter}]}
          ],
          bounds: %{max_int: 3}
        },
        Map.new(opts)
      ),
      check_opts
    )
  end

  defp one(name, call, opts) do
    {fun, args} = call

    Check.run(
      Map.merge(
        %{
          name: "laws_#{name}",
          files: ["test/fixtures/laws.ex"],
          servers: [counter: {Counter, 0}],
          clients: [alice: {Client, fun, args}],
          bounds: %{max_int: 1000}
        },
        Map.new(opts)
      )
    )
  end

  describe "a function that has to hold when a run has ended (finally:)" do
    @tag :full
    test "the lost update: a counterexample that names the function" do
      r = counter("finally_lost", :increment, finally: [{Props, :no_lost}])
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.Laws.Props.no_lost/1"
      assert r.reason =~ "a run that has ended"
      assert length(r.trace) > 5
    end

    test "the repaired client passes" do
      r = counter("finally_ok", :increment_atomically, finally: [{Props, :no_lost}])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  describe "a function that has to hold in every state (invariants:)" do
    @tag :full
    test "holds" do
      r = counter("always_ok", :increment, invariants: [{Props, :bounded}, {Props, :shape}])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "is false in a state that is reached" do
      r = counter("always_bad", :increment_atomically, invariants: [{Props, :never_one}])
      assert r.kind == :counterexample and r.property == "Fix.Laws.Props.never_one/1"
      assert r.reason =~ "a state that is reached"
    end

    @tag :full
    test "next to predicates written in TLA+" do
      r =
        counter("always_mixed", :increment,
          props: "examples/counter/counter_props.tla",
          invariants: ["NoLostIncrement", {Props, :bounded}]
        )

      assert r.kind == :counterexample and r.property == "NoLostIncrement", Check.format(r)
    end
  end

  @tag :full
  test "observe: a function gives what a finished run is reported with, as Elixir terms" do
    r = counter("observe", :increment, observe: {Props, :counter})
    assert r.kind == :pass, Check.format(r)
    assert Enum.sort(r.terminals) == [1, 2]

    r = counter("observe_fixed", :increment_atomically, observe: {Props, :counter})
    assert r.terminals == [2]
  end

  describe "a property function that is not one" do
    @tag :full
    test "it raises: said, with the reason; not a counterexample, not a pass" do
      r = counter("raises", :increment, invariants: [{Props, :raises}])
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "Fix.Laws.Props.raises/1 raised"
    end

    @tag :full
    test "it returns something else" do
      r = counter("maybe", :increment, finally: [{Props, :maybe}])
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "returned :maybe, which is not true or false"
    end

    test "it has an effect" do
      r = counter("sends", :increment, invariants: [{Props, :sends}])
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "Fix.Laws.Props.sends/1"
    end

    test "the scenario says what it takes" do
      assert_raise ArgumentError, ~r/invariants: takes/, fn ->
        counter("bad", :increment, invariants: [:no_lost])
      end

      assert_raise ArgumentError, ~r/unknown checks \[:no_bugs\]/, fn ->
        counter("bad", :increment, checks: [:no_bugs])
      end
    end
  end

  describe "checks: [:one_outcome]" do
    test "the lost update, with no property written at all: two outcomes and a run to the other" do
      r = counter("one_lost", :increment, checks: [:one_outcome])
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
      assert r.reason =~ "2 different observations"
      assert length(r.trace) > 5
      assert length(r.terminals) == 2
    end

    @tag :full
    test "the observations alone decide the verdict without the witness search" do
      r = counter("one_ends", :increment, [checks: [:one_outcome]], one_outcome_trace: false)
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
      assert length(r.terminals) == 2
      assert r.trace == []
      refute r.reason =~ "trace"
      assert length(r.stats.tlc_runs) == 1
    end

    test "the repaired client has one" do
      r = counter("one_ok", :increment_atomically, checks: [:one_outcome])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert length(r.terminals) == 1
    end

    @tag :full
    test "with an observation of the scenario's own" do
      r = counter("one_obs", :increment, checks: [:one_outcome], observe: {Props, :counter})
      assert r.kind == :counterexample and r.property == "one_outcome"
      assert Enum.sort(r.terminals) == [1, 2]
    end
  end

  @tag :full
  test ":no_dead_pids_in_state: a server that remembers a client and does not watch it" do
    room = fn name, monitor? ->
      Check.run(%{
        name: "laws_room_#{name}",
        files: ["test/fixtures/laws.ex"],
        servers: [room: {Fix.Laws.Room, monitor?}],
        clients: [alice: {Fix.Laws.Room, :join, [{:pid, :room}]}],
        checks: [:no_dead_pids_in_state]
      })
    end

    r = room.("forgets", false)
    assert r.kind == :counterexample and r.property == "no_dead_pids_in_state", Check.format(r)
    assert r.reason =~ "still holds the pid"

    r = room.("watches", true)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  @tag :full
  test ":no_unexpected_messages: a message that only the injected handle_info/2 takes" do
    quiet = fn name, how ->
      Check.run(%{
        name: "laws_quiet_#{name}",
        files: ["test/fixtures/laws.ex"],
        servers: [srv: {Fix.Laws.Quiet, 0}],
        clients: [alice: {Fix.Laws.Quiet, :talk, [{:pid, :srv}, how]}],
        checks: [:no_unexpected_messages]
      })
    end

    r = quiet.("sent", :send)
    assert r.kind == :counterexample and r.property == "no_unexpected_messages", Check.format(r)
    assert r.reason =~ "logs it as unexpected"

    r = quiet.("called", :call)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  # Review round 10 (GPT): a pid in the tail of an improper list was not
  # seen, and the check passed. Also: one that a stored closure captured.
  for how <- [:tail, :head, :closure] do
    if how != :closure, do: @tag(:full)

    test ":no_dead_pids_in_state: the pid is in #{(how == :closure && "a closure") || "an improper list (#{how})"}" do
      r =
        Check.run(%{
          name: "laws_room_#{unquote(how)}",
          files: ["test/fixtures/laws.ex"],
          servers: [room: {Fix.Laws.Room, false}],
          clients: [alice: {Fix.Laws.Room, :keep, [{:pid, :room}, unquote(how)]}],
          checks: [:no_dead_pids_in_state]
        })

      assert r.kind == :counterexample and r.property == "no_dead_pids_in_state", Check.format(r)
    end
  end

  describe "refines: an abstract specification, its variables Elixir functions of the view" do
    @abstract [
      {"written with TLX", GlaPlus.Test.AbstractCounter, "AbstractCounter"},
      {"a .tla file", "test/fixtures/abstract_counter_by_hand.tla", "abstract_counter_by_hand"}
    ]

    for {how, spec, module} <- @abstract do
      @tag :full
      test "#{how}: increments refine the counter that goes up by one" do
        for fun <- [:increment_atomically, :increment] do
          r =
            counter("refines_#{fun}", fun,
              refines: [
                {unquote(spec),
                 variables: %{cnt: {Props, :count}}, constants: %{max: 2}, invariants: [:bounded]}
              ]
            )

          assert r.kind == :pass and r.exhaustive, Check.format(r)
        end
      end

      @tag :full
      test "#{how}: a client that sets the counter does not" do
        r =
          Check.run(%{
            name: "laws_refines_set",
            files: ["test/fixtures/laws.ex"],
            servers: [counter: {Counter, 0}],
            clients: [
              alice: {Client, :increment_atomically, [{:pid, :counter}]},
              bob: {Client, :set, [{:pid, :counter}, 0]}
            ],
            bounds: %{max_int: 3},
            refines: [{unquote(spec), variables: %{cnt: {Props, :count}}, constants: %{max: 2}}]
          })

        assert r.kind == :counterexample, Check.format(r)
        assert r.property == "refines #{unquote(module)}"
        assert length(r.trace) > 3
      end

      @tag :full
      test "#{how}: an invariant of the abstract specification" do
        r =
          counter("refines_bound", :increment_atomically,
            refines: [
              {unquote(spec),
               variables: %{cnt: {Props, :count}}, constants: %{max: 1}, invariants: [:bounded]}
            ]
          )

        assert r.kind == :counterexample, Check.format(r)
        assert r.property == "#{unquote(module)}.bounded"
      end
    end

    test "a variable that is not given, one that is not there" do
      assert_raise ArgumentError, ~r/not given: \["cnt"\], not in it: \["count"\]/, fn ->
        counter("refines_bad", :increment,
          refines: [{GlaPlus.Test.AbstractCounter, variables: %{count: {Props, :count}}}]
        )
      end
    end
  end

  describe "what is left when a run has ended" do
    for {check, bad, good, opts} <- [
          {:no_stray_messages, {:leaves_message, []}, {:takes_message, []},
           [keep_alive: [:alice]]},
          {:no_leftover_processes, {:starts_waiter, [false]}, {:starts_waiter, [true]}, []},
          {:no_leftover_monitors, {:monitors, [{:pid, :counter}, false]},
           {:monitors, [{:pid, :counter}, true]}, [keep_alive: [:alice]]},
          {:no_leftover_timers, {:starts_timer, [false]}, {:starts_timer, [true]},
           [keep_alive: [:alice], timer_budgets: %{"laws.ex:44" => 0}]}
        ] do
      @tag :full
      test "#{check}" do
        check = unquote(check)
        opts = unquote(Macro.escape(opts))

        r = one("#{check}_bad", unquote(Macro.escape(bad)), [checks: [check]] ++ opts)
        assert r.kind == :counterexample and r.property == to_string(check), Check.format(r)
        assert r.reason =~ "a run has ended"

        # (not asked for: the same scenario passes)
        r = one("#{check}_unasked", unquote(Macro.escape(bad)), opts)
        assert r.kind == :pass, Check.format(r)

        r = one("#{check}_good", unquote(Macro.escape(good)), [checks: [check]] ++ opts)
        assert r.kind == :pass, Check.format(r)
      end
    end
  end
end
