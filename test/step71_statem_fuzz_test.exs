defmodule GlaPlus.Step71StatemFuzzTest do
  @moduledoc """
  The gen_statem loop is written by hand in the kernel, not translated
  from OTP. Review round 10 found it wrong in one place by reading
  (a thrown result). Here: generated sequences of requests to one state
  machine that uses most of what the loop has (state enter calls,
  postponed events that come back when the state changes, `next_event`,
  replies as actions, a thrown result, an info message, stopping), run
  on the BEAM and in the model. A sequence has one outcome.

      GLA_FUZZ_STATEM=60 GLA_FUZZ_SEED=7 mix test test/step71_statem_fuzz_test.exs
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 3_600_000

  @machine ~S"""
    defmodule Sm do
      @behaviour :gen_statem
      def callback_mode, do: [:handle_event_function, :state_enter]
      def init(n), do: {:ok, :off, {n, []}}

      def handle_event(:enter, old, new, {n, log}), do: {:keep_state, {n, [{old, new} | log]}}

      def handle_event({:call, from}, :get, s, {n, log}),
        do: {:keep_state_and_data, [{:reply, from, {s, n, Enum.reverse(log)}}]}

      def handle_event({:call, from}, :flip, s, d),
        do: {:next_state, if(s == :off, do: :on, else: :off), d, [{:reply, from, :ok}]}

      def handle_event({:call, from}, :same, s, d), do: {:next_state, s, d, [{:reply, from, :ok}]}
      def handle_event(:cast, {:add, k}, :on, {n, log}), do: {:keep_state, {n + k, log}}
      def handle_event(:cast, {:add, _}, :off, _d), do: {:keep_state_and_data, [:postpone]}

      def handle_event({:call, from}, :twice, _s, d),
        do: {:keep_state, d, [{:reply, from, :ok}, {:next_event, :internal, :bump}, {:next_event, :internal, :bump}]}

      def handle_event(:internal, :bump, _s, {n, log}), do: {:keep_state, {n + 1, log}}

      def handle_event({:call, from}, :throw, _s, {n, log}),
        do: throw({:keep_state, {n + 10, log}, [{:reply, from, :thrown}]})

      def handle_event({:call, from}, :later, _s, {n, log}),
        do: {:keep_state, {n, [from | log]}}

      def handle_event({:call, from}, :answer, _s, {n, log}) do
        {waiting, rest} = Enum.split_with(log, &match?({pid, _} when is_pid(pid), &1))
        {:keep_state, {n, rest}, [{:reply, from, length(waiting)} | Enum.map(waiting, &{:reply, &1, :late})]}
      end

      def handle_event(:info, {:tell, pid}, s, _d) do
        send(pid, {:told, s})
        :keep_state_and_data
      end

      def handle_event({:call, from}, {:stop, r}, _s, d), do: {:stop_and_reply, r, [{:reply, from, :bye}], d}
    end
  """

  @ops [
    ~S|:gen_statem.call(s, :flip)|,
    ~S|:gen_statem.call(s, :flip)|,
    ~S|:gen_statem.call(s, :same)|,
    ~S|:gen_statem.cast(s, {:add, 1})|,
    ~S|:gen_statem.cast(s, {:add, 2})|,
    ~S|:gen_statem.call(s, :twice)|,
    ~S|:gen_statem.call(s, :throw)|,
    ~S|(send(s, {:tell, self()}); receive do {:told, x} -> x end)|,
    ~S|:gen_statem.call(s, :get)|
  ]

  defp program do
    ops = for _ <- 1..(2 + :rand.uniform(4)), do: Enum.random(@ops)

    last =
      Enum.random([
        ~S|:gen_statem.call(s, :get)|,
        ~S|{:gen_statem.call(s, {:stop, :normal}), Process.alive?(s)}|,
        ~S|(t = Task.async(fn -> :gen_statem.call(s, :later) end); Process.sleep(50); a = :gen_statem.call(s, :answer); {a, Task.await(t), :gen_statem.call(s, :get)})|
      ])

    lines =
      (ops ++ [last])
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {op, i} -> "  r#{i} = #{op}" end)

    names = Enum.map_join(0..length(ops), ", ", &"r#{&1}")

    "isolated(fn ->\n  {:ok, s} = :gen_statem.start_link(Sm, 0, [])\n#{lines}\n  {#{names}}\nend)\n"
  end

  test "generated sequences of requests to a gen_statem: the BEAM's one outcome" do
    n = String.to_integer(System.get_env("GLA_FUZZ_STATEM") || "10")
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "20261130")
    :rand.seed(:exsss, {seed, seed, seed})

    programs = Enum.uniq(for _ <- 1..n, do: program())
    results = Enum.map(programs, fn p -> {p, hd(Fuzz.Proc.compare([p], helpers: @machine))} end)
    bad = for {p, r} <- results, r != :same, do: {p, r}

    assert bad == [],
           Enum.map_join(bad, "\n", fn {p, r} -> "#{p}   #{inspect(r, limit: 80)}" end)
  end
end
