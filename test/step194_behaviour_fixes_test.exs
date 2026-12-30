defmodule GlaPlus.Step194BehaviourFixesTest do
  @moduledoc """
  Step 194. The timeout `update` and `{:postpone, false}` in a state enter
  call; `:sys.get_state` and the idle timeout of a GenServer; a cast to
  something that is no server; the last reply of a gen_statem to a caller
  on another node; the flush of `demonitor/2`. Each program is run on the
  BEAM too.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, RealRuns, TwoNodes}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @file_ "test/fixtures/behaviour_fixes.ex"
  @fix Fix.BehaviourFixes
  @otp List.to_integer(:erlang.system_info(:otp_release))

  setup_all do
    Loader.compile_file(@file_)
    :ok
  end

  defp check(fun, args) do
    Check.run(%{
      name: "behaviour_fixes_#{fun}",
      files: [@file_],
      clients: [alice: {@fix, fun, args}],
      checks: [:one_outcome],
      skip_generic: ["NoCrash"],
      clock: :quiet,
      bounds: %{max_int: 2000, max_mailbox: 8, max_spawns: 4}
    })
  end

  defp model(fun, args) do
    r = check(fun, args)
    assert is_list(r.terminals), Check.format(r)
    r.terminals |> Enum.map(& &1.alice) |> Enum.uniq()
  end

  defp beam(fun, args, runs) do
    for _ <- 1..runs, uniq: true do
      {pid, ref} = spawn_monitor(fn -> exit({:value, apply(@fix, fun, args)}) end)

      receive do
        {:DOWN, ^ref, :process, ^pid, {:value, value}} -> {:ok, value}
        {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
      after
        10_000 -> flunk("#{fun} did not end on the BEAM")
      end
    end
  end

  defp same(fun, args, expected, runs \\ 1) do
    assert beam(fun, args, runs) == [ok: expected]
    assert model(fun, args) == [ok: expected]
  end

  # For a program whose timers have one order. (They are 40 ms apart, or more.)
  defp same_order(fun, args, expected) do
    RealRuns.on_time([ok: expected], 20, fn -> beam(fun, args, 1) end)
    assert model(fun, args) == [ok: expected]
  end

  @n {:timeout, :n}
  @o {:timeout, :o}

  # {what, the machine's plan, the events it is sent, what it sees}
  for {what, plan, events, seen, tier} <- [
        {"of the event timeout that the callback asked for",
         %{
           {:a, :go} => {:next, :b, [{:timeout, 300, :x}, {@o, 100, :other}]},
           {:enter, :b} => [{:timeout, :update, :new}]
         }, [:go], [{:b, :timeout, :new}, {:b, @o, :other}], :fast},
        {"of a state timeout that the callback asked for",
         %{
           {:a, :go} => {:next, :b, [{:state_timeout, 300, :x}, {@o, 100, :other}]},
           {:enter, :b} => [{:state_timeout, :update, :new}]
         }, [:go], [{:b, :state_timeout, :new}, {:b, @o, :other}], :full},
        {"of a timer that runs and that the callback gave a new time",
         %{
           :init => [{@n, 100, :old}],
           {:a, :go} => {:next, :b, [{@n, 300, :x}, {@o, 200, :other}]},
           {:enter, :b} => [{@n, :update, :new}]
         }, [:go], [{:b, @n, :new}, {:b, @o, :other}], :full},
        {"of a timer that runs and that the callback cancelled",
         %{
           :init => [{@n, 100, :old}],
           {:a, :go} => {:next, :b, [{@n, :cancel}, {@o, 200, :other}]},
           {:enter, :b} => [{@n, :update, :new}]
         }, [:go], [{:b, @n, :new}, {:b, @o, :other}], :full},
        {"of a state timeout that runs, after repeat_state",
         %{
           :init => [{:state_timeout, 100, :old}],
           {:a, :go} => {:repeat, [{:state_timeout, 300, :x}, {@o, 200, :other}]},
           {:enter, :a} => [{:state_timeout, :update, :new}]
         }, [:go], [{:a, :state_timeout, :new}, {:a, @o, :other}], :full},
        {"of a timer that init/1 asked for",
         %{:init => [{@n, 300, :x}, {@o, 100, :other}], :init_enter => :n}, [],
         [{:a, @n, :new}, {:a, @o, :other}], :full},
        {"in the callback, and a time in the enter call",
         %{
           :init => [{@n, 100, :old}],
           {:a, :go} => {:next, :b, [{@n, :update, :x}, {@o, 200, :other}]},
           {:enter, :b} => [{@n, 300, :new}]
         }, [:go], [{:b, @o, :other}, {:b, @n, :new}], :full}
      ] do
    @tag tier
    test "update in a state enter call: #{what}" do
      plan = unquote(Macro.escape(plan))
      events = unquote(events)
      go = for e <- events, do: {:a, :cast, e}
      same_order(:machine, [plan, events], go ++ unquote(Macro.escape(seen)))
    end
  end

  for {what, first, enter, events, seen, tier} <- [
        {"after repeat_state", {:repeat, [:postpone]}, [{:postpone, false}], [:e, :go],
         [a: :e, a: :go], :fast},
        {"after repeat_state, with an event postponed before", {:repeat, [:postpone]},
         [{:postpone, false}], [:f, :e, :go], [a: :f, a: :e, a: :go, b: :f], :full},
        {"after next_state", {:next, :c, [:postpone]}, [{:postpone, false}], [:e, :go],
         [a: :e, c: :go], :full},
        {"none, after repeat_state", {:repeat, [:postpone]}, [], [:e, :go],
         [a: :e, a: :go, b: :e], :full}
      ] do
    @tag tier
    test "{:postpone, false} in a state enter call: #{what}" do
      plan = %{
        {:a, :e} => unquote(Macro.escape(first)),
        {:a, :f} => {:keep, [:postpone]},
        {:enter, :a} => unquote(enter),
        {:enter, :c} => unquote(enter),
        {:a, :go} => {:next, :b, []}
      }

      seen = for {state, content} <- unquote(seen), do: {state, :cast, content}
      same(:machine, [plan, unquote(events)], seen)
    end
  end

  test ":sys.get_state begins the idle timeout again" do
    same_order(:idle, [:init, 200, 1], {:mark, :timeout})
  end

  @tag :full
  test ":sys.get_state begins the idle timeout again, each time and after any callback" do
    same_order(:idle, [:init, 200, 3], {:mark, :timeout})
    same_order(:idle, [:cast, 200, 1], {:mark, :timeout})
    # (a shorter one comes first)
    same_order(:idle, [:init, 110, 1], {:timeout, :mark})
  end

  if @otp >= 28 do
    @tag :full
    test ":sys.get_state leaves the timer of {:timeout, Time, Message} as it is" do
      same_order(:idle, [:init, {:timeout, 200, :mine}, 1], {:mine, :mark})
      same_order(:idle, [:cast, {:timeout, 200, :timeout}, 1], {:timeout, :mark})
    end
  end

  @no List.duplicate(:function_clause, 3)
  @yes [:ok, :ok, :ok]

  test "a cast to what is no server is a FunctionClauseError" do
    bad = ["x", 1, [], {:a, :b, :c}, {:a, 1}, {:global, 1, 2}, %{}]
    good = [:nobody, nil, {:nobody, :nonode@nohost}, {:global, "n"}, {:via, Registry, {Nope, 1}}]

    same(
      :casts,
      [bad ++ good],
      [@no, @no, @no, @yes] ++ List.duplicate(@no, 7) ++ List.duplicate(@yes, 5)
    )
  end

  @tag :full
  test "a cast to {:ok, pid}, and nothing rescues" do
    assert [{:exit, {:function_clause, _}}] = beam(:slip, [], 1)
    assert [{:exit, {:function_clause, _}}] = model(:slip, [])
  end

  for {how, opts} <-
        for(
          h <- [:tagged_spawn, :tagged_monitor, :spawn_monitor],
          o <- [[:flush, :info], [:flush]],
          do: {h, o}
        ) do
    if {how, opts} != {:tagged_spawn, [:flush, :info]}, do: @tag(:full)

    test "demonitor with #{inspect(opts)}: #{how}" do
      opts = unquote(opts)
      down = if unquote(how) == :spawn_monitor, do: :DOWN, else: :event
      info = :info not in opts

      expected =
        {{true, [DOWN: :forged, event: :forged]},
         {info, [DOWN: :forged, event: :forged, other: :forged]},
         {info, [{:event, :forged}, {:event, :four}, {down, :normal}]}, {info, [b: :forged]}}

      same(:flush, [unquote(how), opts], expected, 50)
    end
  end

  describe "two nodes" do
    setup do
      dir = Path.join(System.tmp_dir!(), "gla_behaviour_#{System.unique_integer([:positive])}")
      :ok = TwoNodes.compile(dir, [@file_])
      on_exit(fn -> File.rm_rf!(dir) end)
      {:ok, dir: dir}
    end

    for {request, reason} <- [
          stop: :normal,
          stop_data: {:shutdown, 1},
          throw: :shutdown,
          two: :normal,
          bad: :bad_action
        ] do
      if request != :stop, do: @tag(:full)

      test "the reply of a gen_statem that ends arrives: #{request}", %{dir: dir} do
        ask = unquote(:"ask_#{request}")

        r =
          Check.run(%{
            name: "behaviour_fixes_#{ask}",
            files: [@file_],
            nodes: [left: [:alice], right: [:bob]],
            clients: [
              alice: {@fix, ask, [{:pid, :bob}]},
              bob: {@fix, :serves, [{:pid, :alice}]}
            ],
            keep_alive: [:alice, :bob],
            checks: [:one_outcome],
            skip_generic: ["NoCrash"],
            bounds: %{max_spawns: 1}
          })

        expected =
          {{:ok, {:function_clause, :function_clause, :bye}},
           {:ok, unquote(Macro.escape(reason))}}

        assert is_list(r.terminals), Check.format(r)
        assert Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})) == [expected]
        assert RealRuns.two(dir, @fix, ask, :serves) == expected
      end
    end
  end
end
