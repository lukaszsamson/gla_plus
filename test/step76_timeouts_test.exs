defmodule GlaPlus.Step76TimeoutsTest do
  @moduledoc """
  A start and a stop with a finite timeout, against the BEAM.

  `GenServer.start_link(m, a, timeout: t)`: when `init/1` has not
  returned in time the start unlinks the process, kills it and returns
  `{:error, :timeout}`. `GenServer.stop(s, reason, t)`: the caller exits
  with `:timeout` when the answer to the request, or then the end of the
  server, does not come in time; the server still has the request and
  ends when it gets to it, and its answer is dropped.

  The clock is `:quiet` here (time passes only when nothing else can
  happen), so each program has the one outcome it has on the BEAM.
  Without a clock either timeout may happen at any moment while the
  caller waits; a start's within the bound `max_call_timeouts`.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @helpers ~S"""
    defmodule Slow do
      use GenServer

      def init({:block, tell}) do
        send(tell, {:in_init, self()})
        receive do
          :never -> :ok
        end
      end

      def init(s), do: {:ok, s}
      def handle_call(:get, _from, s), do: {:reply, s, s}

      def handle_info({:block, tell}, s) do
        send(tell, :blocked)
        receive do
          :go -> :ok
        end
        {:noreply, s}
      end

      def terminate(_reason, {:block_term, tell}) do
        send(tell, :in_terminate)
        receive do
          :go -> :ok
        end
      end

      def terminate(_reason, _s), do: :ok
    end

    defmodule SlowSm do
      @behaviour :gen_statem
      def callback_mode, do: :handle_event_function
      def init({:block, tell}) do
        send(tell, {:in_init, self()})
        receive do
          :never -> :ok
        end
      end
      def init(d), do: {:ok, :a, d}
      def handle_event({:call, from}, :get, s, d), do: {:keep_state_and_data, [{:reply, from, {s, d}}]}
    end
  """

  defp same(source) do
    assert Fuzz.Proc.compare([source], helpers: @helpers, call_timeouts: 1) == [:same]
  end

  @tag :full
  test "init/1 does not return in time: {:error, :timeout}, the process is killed, no EXIT" do
    for start <- [
          "GenServer.start_link(Slow, {:block, self()}, timeout: 50)",
          "GenServer.start(Slow, {:block, self()}, timeout: 50)",
          ":gen_statem.start_link(SlowSm, {:block, self()}, timeout: 50)"
        ] do
      same("""
      isolated(fn ->
        Process.flag(:trap_exit, true)
        r = #{start}
        pid = receive do {:in_init, pid} -> pid end
        ref = Process.monitor(pid)
        down = receive do {:DOWN, ^ref, _, _, why} -> why end
        {r, down, receive do {:EXIT, _, why} -> why after 0 -> :no_exit end}
      end)
      """)
    end
  end

  @tag :full
  test "init/1 returns in time: the timeout changes nothing" do
    same("""
    isolated(fn ->
      {:ok, p} = GenServer.start_link(Slow, 7, timeout: 50)
      {:ok, q} = :gen_statem.start_link(SlowSm, 8, timeout: 50)
      {GenServer.call(p, :get), :gen_statem.call(q, :get)}
    end)
    """)
  end

  # Leave time for the system reply even on a busy machine. A late
  # reply can give proc_lib a negative remaining timeout (step 138).
  # terminate/2 still cannot finish until the timed-out caller sends :go.
  test "stop: terminate/2 does not end in time; the caller exits, the server ends later" do
    same("""
    isolated(fn ->
      {:ok, p} = GenServer.start(Slow, {:block_term, self()})
      r = try do GenServer.stop(p, :normal, 500) catch :exit, e -> e end
      seen = receive do :in_terminate -> true after 0 -> false end
      alive = Process.alive?(p)
      ref = Process.monitor(p)
      send(p, :go)
      down = receive do {:DOWN, ^ref, _, _, why} -> why end
      {r, seen, alive, down, receive do m -> m after 0 -> :nothing end}
    end)
    """)
  end

  @tag :full
  test "stop: the server does not get to the request in time; its answer is dropped" do
    for stop <- ["GenServer.stop(p, :normal, 50)", ":gen_server.stop(p, :normal, 50)"] do
      same("""
      isolated(fn ->
        {:ok, p} = GenServer.start(Slow, 0)
        send(p, {:block, self()})
        receive do :blocked -> :ok end
        r = try do #{stop} catch :exit, e -> e end
        ref = Process.monitor(p)
        send(p, :go)
        down = receive do {:DOWN, ^ref, _, _, why} -> why end
        {r, down, receive do m -> m after 0 -> :nothing end}
      end)
      """)
    end
  end

  @tag :full
  test "stop: in time, the timeout changes nothing" do
    same("""
    isolated(fn ->
      {:ok, p} = GenServer.start(Slow, 0)
      {GenServer.stop(p, :normal, 50), Process.alive?(p)}
    end)
    """)
  end
end
