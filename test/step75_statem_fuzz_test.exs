defmodule GlaPlus.Step75StatemFuzzTest do
  @moduledoc """
  Generated programs with a gen_statem, as in
  test/step75_hand_models_fuzz_test.exs:

    * callbacks that return what the request carries: lists of actions
      made of timeouts of 0 and their cancels, a change of state,
      `next_event`, `postpone` and `{:postpone, false}`;
    * a function per state, enter calls and `terminate/3`, with timeouts
      that fire: the time of each kind is its own, so that no two things
      happen at one moment.

  Every program has one outcome on the BEAM, and the model must have
  that one and no other. Where time is in the program, the model's
  clock moves only when nothing else can happen (`clock: :quiet`), and
  the program keeps 20 ms and more between any two moments.

      GLA_FUZZ_HAND=60 GLA_FUZZ_SEED=7 mix test test/step75_statem_fuzz_test.exs
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 3_600_000

  @helpers ~S"""
    defmodule Am do
      @behaviour :gen_statem
      def callback_mode, do: :handle_event_function
      def init(_), do: {:ok, :a, []}

      def handle_event({:call, from}, :get, s, log),
        do: {:keep_state_and_data, [{:reply, from, {s, Enum.reverse(log)}}]}

      def handle_event(_type, {:stay, actions}, _s, _log), do: {:keep_state_and_data, actions}
      def handle_event(_type, {:goto, s, actions}, _s, log), do: {:next_state, s, log, actions}
      def handle_event(type, content, s, log), do: {:keep_state, [{s, type, content} | log]}
    end

    def nap(n) do
      receive do
      after
        n -> :ok
      end
    end

    defmodule Sf do
      @behaviour :gen_statem
      def callback_mode, do: [:state_functions, :state_enter]
      def init(plan), do: {:ok, :a, {plan, []}}
      def a(t, c, d), do: ev(:a, t, c, d)
      def b(t, c, d), do: ev(:b, t, c, d)
      def c(t, c, d), do: ev(:c, t, c, d)

      defp ev(s, :enter, old, {plan, log}),
        do: {:keep_state, {plan, [{:enter, old, s} | log]}, Map.get(plan, s, [])}

      defp ev(s, {:call, from}, :get, {_, log}),
        do: {:keep_state_and_data, [{:reply, from, {s, Enum.reverse(log)}}]}

      defp ev(_s, {:call, from}, {:stop, r}, d), do: {:stop_and_reply, r, [{:reply, from, :ok}], d}
      defp ev(_s, _t, {:stay, actions}, _d), do: {:keep_state_and_data, actions}
      defp ev(_s, _t, {:goto, s2, actions}, d), do: {:next_state, s2, d, actions}
      defp ev(_s, _t, {:again, actions}, d), do: {:repeat_state, d, actions}
      defp ev(s, t, c, {plan, log}), do: {:keep_state, {plan, [{s, t, c} | log]}}

      def terminate(reason, s, {plan, log}), do: send(plan.owner, {:terminated, reason, s, length(log)})
    end
  """

  defp seed! do
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "20261130")
    :rand.seed(:exsss, {seed, seed, seed})
  end

  defp count, do: String.to_integer(System.get_env("GLA_FUZZ_HAND") || "8")

  defp check(programs, opts) do
    programs = Enum.uniq(programs)

    bad =
      for p <- programs,
          r = hd(Fuzz.Proc.compare([p], [helpers: @helpers] ++ opts)),
          r != :same,
          do: {p, r}

    assert bad == [],
           Enum.map_join(bad, "\n", fn {p, r} ->
             "#{p}   #{inspect(r, limit: 400, printable_limit: 4000)}"
           end)
  end

  # ---- gen_statem: actions -------------------------------------------

  defp action(depth) do
    simple = [
      "{:state_timeout, 0, :s#{:rand.uniform(2)}}",
      "{:state_timeout, 0, :s#{:rand.uniform(2)}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 0, :x#{:rand.uniform(2)}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 0, :x#{:rand.uniform(2)}}",
      "{:timeout, 0, :e#{:rand.uniform(2)}}",
      "{:timeout, 0, :e#{:rand.uniform(2)}}",
      "{:state_timeout, :cancel}",
      "{{:timeout, :n#{:rand.uniform(2)}}, :cancel}",
      "{:timeout, :cancel}",
      "{:state_timeout, :infinity, :never}",
      "{:state_timeout, :update, :u#{:rand.uniform(2)}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, :update, :u#{:rand.uniform(2)}}",
      "{:timeout, :update, :u#{:rand.uniform(2)}}",
      "{:state_timeout, 5000, :late}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 5000, :late}",
      "{:next_event, :internal, :mark#{:rand.uniform(2)}}",
      "{:postpone, false}"
    ]

    if depth > 0 and :rand.uniform(3) == 1,
      do: "{:next_event, :internal, #{result(depth - 1, false)}}",
      else: Enum.random(simple)
  end

  # (an event that is postponed comes back when the state changes: one
  # that changes the state itself, or inserts an event that does, would
  # come back for ever)
  defp result(depth, cast?) do
    actions = for _ <- 1..:rand.uniform(3), do: action(depth)

    case :rand.uniform(3) do
      1 ->
        "{:goto, :#{Enum.random(~w(a b c))}, [#{Enum.join(actions, ", ")}]}"

      2 when cast? ->
        flat = for _ <- 1..:rand.uniform(3), do: action(0)
        "{:stay, [#{Enum.join(Enum.shuffle([":postpone" | flat]), ", ")}]}"

      _ ->
        "{:stay, [#{Enum.join(actions, ", ")}]}"
    end
  end

  defp statem_program do
    casts = for _ <- 1..(1 + :rand.uniform(3)), do: "  :gen_statem.cast(s, #{result(2, true)})"

    "isolated(fn ->\n  {:ok, s} = :gen_statem.start_link(Am, [], [])\n#{Enum.join(casts, "\n")}\n  :gen_statem.call(s, :get)\nend)\n"
  end

  @tag :full
  test "gen_statem: generated lists of actions (timeouts of 0, cancels, next_event, postpone)" do
    seed!()
    check(for(_ <- 1..(3 * count()), do: statem_program()), [])
  end

  # ---- gen_statem: a function per state, enter calls, timeouts that fire
  #
  # Casts are sent together, then the program waits 600 ms. A timeout a
  # cast sets has the time of its kind (100, 150, 200, 250); one that
  # the entry of a state sets has 130 or 135, counted from that entry.
  # What a timeout carries is a mark or a change of state with actions
  # that set no further time: so no two things are due within 20 ms.

  defp mark, do: ":k#{:rand.uniform(3)}"

  defp untimed do
    Enum.random([
      "{:next_event, :internal, #{mark()}}",
      "{:state_timeout, :cancel}",
      "{{:timeout, :n#{:rand.uniform(2)}}, :cancel}",
      "{:timeout, :cancel}",
      "{:state_timeout, :update, #{mark()}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, :update, #{mark()}}",
      "{:timeout, :update, #{mark()}}",
      "{:postpone, false}"
    ])
  end

  defp carried do
    flat = for _ <- 1..(:rand.uniform(3) - 1)//1, do: untimed()

    Enum.random([
      mark(),
      mark(),
      "{:goto, :#{Enum.random(~w(a b c))}, [#{Enum.join(flat, ", ")}]}",
      "{:again, [#{Enum.join(flat, ", ")}]}",
      "{:stay, [#{Enum.join(flat, ", ")}]}"
    ])
  end

  defp timed do
    Enum.random([
      "{:state_timeout, 100, #{carried()}}",
      "{{:timeout, :n1}, 150, #{carried()}}",
      "{{:timeout, :n2}, 200, #{carried()}}",
      "{:timeout, 250, #{carried()}}",
      "{:state_timeout, 0, #{mark()}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 0, #{mark()}}"
    ])
  end

  defp sf_cast(postpone?) do
    actions =
      for _ <- 1..:rand.uniform(3), do: if(:rand.uniform(2) == 1, do: timed(), else: untimed())

    case :rand.uniform(6) do
      1 when postpone? ->
        "{:stay, [#{Enum.join([":postpone" | for(_ <- 1..2, do: untimed())], ", ")}]}"

      x when x <= 3 ->
        "{:goto, :#{Enum.random(~w(a b c))}, [#{Enum.join(actions, ", ")}]}"

      4 ->
        "{:again, [#{Enum.join(actions, ", ")}]}"

      _ ->
        "{:stay, [#{Enum.join(actions, ", ")}]}"
    end
  end

  defp entry do
    Enum.random([
      "[]",
      "[]",
      "[{:state_timeout, 130, #{mark()}}]",
      "[{:timeout, 135, #{mark()}}]",
      "[{{:timeout, :n1}, :cancel}]",
      "[{:state_timeout, 130, #{mark()}}, {{:timeout, :n2}, :cancel}]"
    ])
  end

  defp sf_program do
    rounds =
      for _ <- 1..:rand.uniform(3) do
        casts = for _ <- 1..:rand.uniform(2), do: "  :gen_statem.cast(s, #{sf_cast(true)})"
        Enum.join(casts ++ ["  nap(600)"], "\n")
      end

    stop = Enum.random([":normal", ":shutdown", "{:shutdown, :x}"])

    """
    isolated(fn ->
      Process.flag(:trap_exit, true)
      plan = %{owner: self(), a: #{entry()}, b: #{entry()}, c: #{entry()}}
      {:ok, s} = :gen_statem.start_link(Sf, plan, [])
    #{Enum.join(rounds, "\n")}
      got = :gen_statem.call(s, :get)
      :ok = :gen_statem.call(s, {:stop, #{stop}})
      t = receive do {:terminated, r, st, n} -> {r, st, n} after 1000 -> :none end
      e = receive do {:EXIT, ^s, r} -> r after 1000 -> :none end
      {got, t, e}
    end)
    """
  end

  @tag :full
  test "gen_statem: a function per state, enter calls, timeouts that fire, terminate/3" do
    seed!()
    check(for(_ <- 1..(3 * count()), do: sf_program()), mailbox: 8, timer_fires: 12)
  end
end
