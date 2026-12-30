defmodule GlaPlus.Step202StatemTest do
  @moduledoc """
  Step 202. What `campaigns/gen_statem/` found the model of `:gen_statem` to
  have differently: when the timeouts of a callback start, the reasons after
  a bad action of a state enter call, `repeat_state` from a state enter call,
  and a `'$gen_call'` message whose from is no `{pid, tag}` (a GenServer's
  too). Each program is run on the BEAM and in the model.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, RealRuns}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @file_ "test/fixtures/statem202.ex"
  @fix Fix.Statem202

  setup_all do
    Loader.compile_file(@file_)
    :ok
  end

  defp check(fun, args, opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "statem202_#{fun}",
          files: [@file_],
          clients: [alice: {@fix, fun, args}],
          checks: [:one_outcome],
          skip_generic: ["NoCrash"],
          clock: :quiet,
          bounds: %{
            max_int: 5000,
            min_int: -5,
            max_mailbox: 8,
            max_spawns: 12,
            max_timer_fires: 30
          }
        },
        Map.new(opts)
      )
    )
  end

  defp beam(fun, args) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(@fix, fun, args)}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, value}} -> value
    after
      20_000 -> flunk("#{fun} did not end on the BEAM")
    end
  end

  defp same(fun, args, expected) do
    assert beam(fun, args) == expected
    in_model(fun, args, expected)
  end

  defp in_model(fun, args, expected) do
    r = check(fun, args)
    assert is_list(r.terminals), Check.format(r)
    assert r.terminals |> Enum.map(& &1.alice) |> Enum.uniq() == [ok: expected]
  end

  # [{plan, steps, what the machine tells}]
  defp machines(programs) do
    {args, told} = args(programs)
    same(:machines, [args], told)
  end

  # ... whose timers have one order (they are 100 ms apart)
  defp machines_in_order(programs) do
    {args, told} = args(programs)
    RealRuns.on_time(told, 50, fn -> beam(:machines, [args]) end)
    in_model(:machines, [args], told)
  end

  defp args(programs) do
    args = for {plan, steps, told} <- programs, do: {plan, steps, length(told)}
    {args, for({_, _, told} <- programs, do: told)}
  end

  @n {:timeout, :n}
  @m {:timeout, :m}

  describe "the timeouts of a callback start after the state enter call:" do
    test "a state timeout, and a state enter call that takes time" do
      machines_in_order([
        # (due at 500 ms, not at 200; the cast comes at 400)
        {%{
           {:a, :go} => {:next, :b, [{:state_timeout, 200, :s}]},
           {:enter, :b} => {:sleep, 300, {:keep, []}}
         }, [:go, {:nap, 400}, :e],
         [{:a, :cast, :go, 0}, {:b, :cast, :e, 1}, {:b, :state_timeout, :s, 1}]}
      ])
    end

    @tag :full
    test "after init/1, after repeat_state, and beside one of the enter call" do
      machines_in_order([
        {%{init: [{@n, 200, :x}]} |> Map.put({:enter, :a}, {:sleep, 300, {:keep, []}}),
         [{:nap, 400}, :e], [{:a, :cast, :e, 0}, {:a, @n, :x, 0}]},
        {%{
           {:a, :go} => {:repeat, [{:state_timeout, 200, :s}]},
           {:enter, :a} => {:until, 1, {:keep, []}, {:sleep, 300, {:keep, []}}}
         }, [:go, {:nap, 400}, :e],
         [{:a, :cast, :go, 0}, {:a, :cast, :e, 1}, {:a, :state_timeout, :s, 1}]},
        {%{
           {:a, :go} => {:next, :b, [{@n, 300, :x}]},
           {:enter, :b} => {:sleep, 200, {:keep, [{:state_timeout, 200, :s}]}}
         }, [:go], [{:a, :cast, :go, 0}, {:b, :state_timeout, :s, 1}, {:b, @n, :x, 1}]}
      ])
    end

    @tag :full
    test "one that the enter call replaces or cancels, and timeouts of 0" do
      machines_in_order([
        {%{
           {:a, :go} => {:next, :b, [{@n, 100, :x}, {@m, 300, :y}]},
           {:enter, :b} => {:sleep, 200, {:keep, [{@n, 500, :z}]}}
         }, [:go], [{:a, :cast, :go, 0}, {:b, @m, :y, 1}, {:b, @n, :z, 1}]},
        {%{
           {:a, :go} => {:next, :b, [{@n, 100, :x}, {@m, 300, :y}]},
           {:enter, :b} => {:sleep, 200, {:keep, [{@n, :cancel}]}}
         }, [:go], [{:a, :cast, :go, 0}, {:b, @m, :y, 1}]},
        {%{
           {:a, :go} => {:next, :b, [{@n, 0, :x}, {@m, 0, :y}]},
           {:enter, :b} => {:keep, [{:state_timeout, 0, :s}, {@n, 0, :z}]}
         }, [:go],
         [{:a, :cast, :go, 0}, {:b, @m, :y, 1}, {:b, :state_timeout, :s, 1}, {:b, @n, :z, 1}]}
      ])
    end
  end

  test "the update of an event timeout is a timeout of 0" do
    machines_in_order([
      {%{:init => [{:timeout, 300, :x}], {:a, :go} => {:keep, [{:timeout, :update, :y}]}}, [:go],
       [{:a, :cast, :go, 0}, {:a, :timeout, :y, 0}]},
      # (one that waits for an enter call is never updated)
      {%{
         {:a, :go} => {:next, :b, [{:timeout, 300, :x}, {@n, 100, :n}]},
         {:enter, :b} => {:keep, [{:timeout, :update, :y}]}
       }, [:go], [{:a, :cast, :go, 0}, {:b, :timeout, :y, 1}, {:b, @n, :n, 1}]}
    ])
  end

  test "the reason after a bad action" do
    enter = :bad_state_enter_action_from_state_function
    action = :bad_action_from_state_function

    of_enter =
      for {act, reason} <- [
            {:postpone, enter},
            {{:postpone, true}, action},
            {{:next_event, :cast, 1}, enter},
            {{:next_event, :nonsense, 1}, enter},
            {{:hibernate, 1}, action},
            {{:state_timeout, -1, 1}, action}
          ] do
        {%{{:a, :go} => {:next, :b, []}, {:enter, :b} => {:count, [act]}}, [:go],
         [{:a, :cast, :go, 0}, {:terminate, {reason, act}, :b, 2}]}
      end

    of_event =
      for act <- [{:next_event, :nonsense, 1}, {:hibernate, 1}] do
        {%{{:a, :go} => {:next, :b, [act]}}, [:go],
         [{:a, :cast, :go, 0}, {:terminate, {action, act}, :b, 1}]}
      end

    machines(of_enter ++ of_event)
  end

  test "the state and data of terminate/3 after a state enter call" do
    machines(
      for {how, reason, state, n} <- [
            {:raise, ArgumentError, :a, 0},
            {{:exit, :shutdown}, :shutdown, :a, 0},
            {{:stop, :shutdown}, :shutdown, :b, 1},
            {{:give, :nonsense}, {:bad_return_from_state_function, :nonsense}, :b, 1},
            {{:give, {:next_state, :c, 1}},
             {:bad_state_enter_return_from_state_function, {:next_state, :c, 1}}, :b, 1}
          ] do
        {%{{:a, :go} => {:next, :b, []}, {:enter, :b} => how}, [:go],
         [{:a, :cast, :go, 0}, {:terminate, reason, state, n}]}
      end
    )
  end

  describe "repeat_state from a state enter call:" do
    test "each repetition has the same old state" do
      machines([
        {%{
           :tell_enter => true,
           {:a, :go} => {:next, :b, []},
           {:enter, :b} => {:until, 3, {:repeat, []}, {:keep, []}}
         }, [:go, :e],
         [
           {:enter, :a, :a, 0},
           {:a, :cast, :go, 0},
           {:enter, :a, :b, 1},
           {:enter, :a, :b, 2},
           {:enter, :a, :b, 3},
           {:b, :cast, :e, 3}
         ]}
      ])
    end

    @tag :full
    test "after init/1, and timeouts of the callback and of each repetition" do
      machines_in_order([
        {%{
           :init => [{@n, 100, :x}, {:state_timeout, 300, :s}],
           :tell_enter => true,
           {:enter, :a} => {:until, 2, {:repeat, [{@n, 500, :y}, {@m, 200, :m}]}, {:keep, []}}
         }, [],
         [
           {:enter, :a, :a, 0},
           {:enter, :a, :a, 1},
           {:enter, :a, :a, 2},
           {:a, @m, :m, 2},
           {:a, :state_timeout, :s, 2},
           {:a, @n, :y, 2}
         ]}
      ])
    end

    @tag :full
    test "{:postpone, false} of one of the repetitions" do
      told = [{:a, :cast, :f, 0}, {:a, :cast, :go, 0}]

      programs =
        for {first, last, seen} <- [
              {[{:postpone, false}], [], [{:b, :cast, :f, 2}]},
              {[], [{:postpone, false}], [{:b, :cast, :f, 2}]},
              {[{:postpone, false}], [{:postpone, false}], [{:b, :cast, :f, 2}]},
              {[], [], [{:b, :cast, :f, 2}, {:b, :cast, :go, 2}]}
            ] do
          {%{
             {:a, :f} => {:keep, [:postpone]},
             {:a, :go} => {:next, :b, [:postpone]},
             {:enter, :b} => {:until, 2, {:repeat, first}, {:keep, last}}
           }, [:f, :go, :e], told ++ seen ++ [{:b, :cast, :e, 2}]}
        end

      machines(programs)
    end

    @tag :full
    test "terminate/3 after one that ends the machine" do
      machines(
        for {how, reason, state, n} <- [
              {:raise, ArgumentError, :a, 0},
              {{:stop, :shutdown}, :shutdown, :b, 3}
            ] do
          {%{{:a, :go} => {:next, :b, []}, {:enter, :b} => {:until, 3, {:repeat, []}, how}},
           [:go], [{:a, :cast, :go, 0}, {:terminate, reason, state, n}]}
        end
      )
    end

    @tag :full
    test "for ever: the check comes to an end" do
      r = check(:endless, [[{@n, 100, :x}, {:state_timeout, 0, :s}]])
      # (no run has an end, which the check says)
      assert r.kind == :inconclusive and r.reason =~ "vacuous", Check.format(r)
      assert r.stats.distinct < 100
    end
  end

  describe "a '$gen_call' whose from is no {pid, tag}:" do
    test "gen_statem has an event {:call, from}" do
      froms = [:nobody, 1, {}, {:nobody, 1}, {1, 2, 3}, [:alias], nil]
      same(:odd_statem, [froms], for(from <- froms, do: {{:call, from}, :hello}))
    end

    test "gen_server calls handle_call/3" do
      told = fn what -> for from <- [:nobody, {:nobody, 1}], do: {:call, what, from} end
      args = &[[:nobody, {:nobody, 1}], &1, &2]

      for {what, then_} <- [
            noreply: [info: :after],
            continue: [continue: :more, info: :after]
          ] do
        same(
          :odd_server,
          args.(what, length(then_) + 1),
          for(call <- told.(what), do: [call | then_])
        )
      end
    end

    # (with an error the reason is function_clause on the BEAM, but only
    # where the report is logged)
    @tag :full
    test "gen_server: a reply to it, or the end of the server, stops the check" do
      for what <- [:reply, :stop_reply, :stop, :bad, :exit] do
        r = check(:odd_server, [[:nobody], what, 1])
        assert r.kind == :unsupported, Check.format(r)
        assert r.reason =~ "$gen_call"
      end
    end
  end
end
