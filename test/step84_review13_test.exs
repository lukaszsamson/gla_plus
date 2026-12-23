defmodule GlaPlus.Step84Review13Test do
  @moduledoc """
  What a second look at the fixes of step 80 found, each compared with
  the BEAM:

    * a state enter call that returns something that is no result (or
      throws it): `terminate/3` gets the NEW state and data; only an
      exception in the call leaves it the old ones (the fix for the
      exception had taken the old ones for both);
    * `Process.info(pid, :registered_name)` after `Process.exit(pid, r)`
      is a signal to that process and arrives behind the exit signal, as
      `alive?/1` does;
    * `Process.link/1` to a process whose linked peer has ended waits
      for that link exit, as `Process.monitor/1` does;
    * `:ets.setopts/2` with an option given twice is badarg;
    * a `'$gen_call'` message whose from is no `{pid, tag}` stops the
      check (gen_server hands it to `handle_call/3` as it is).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @helpers ~S"""
    defmodule EnterM do
      @behaviour :gen_statem
      def callback_mode, do: [:handle_event_function, :state_enter]
      def init({to, how}), do: {:ok, :a, {to, how, 1}}
      def handle_event(:enter, _old, :b, {to, :bad_return, n}), do: {:next_state, :c, {to, :bad_return, n + 100}}
      def handle_event(:enter, _old, :b, {_to, :throw, _n}), do: throw(:no_result)
      def handle_event(:enter, _old, :b, {_to, :exit, _n}), do: exit(:enter_exit)
      def handle_event(:enter, _old, :b, {_to, :raise, _n}), do: raise("enter")
      def handle_event(:enter, _old, _s, _d), do: :keep_state_and_data
      def handle_event({:call, from}, :go, :a, {to, how, n}), do: {:next_state, :b, {to, how, n + 1}, [{:reply, from, :ok}]}
      def terminate(_r, state, {to, _how, n}), do: send(to, {:terminated, state, n})
    end

    defmodule RawSrv do
      use GenServer
      def init(s), do: {:ok, s}
      def handle_call(:dump, _from, s), do: {:reply, Enum.reverse(s), s}
      def handle_call(m, _from, s), do: {:noreply, [{:call, m} | s]}
      def handle_info(m, s), do: {:noreply, [{:info, m} | s]}
    end
  """

  defp compare(src, opts \\ []), do: Fuzz.Proc.compare([src], [helpers: @helpers] ++ opts)

  # (bad_return and throw: the BEAM gives terminate/3 {:b, 2}; exit and
  # raise: {:a, 1})
  for how <- [:bad_return, :throw, :exit, :raise] do
    @tag :full
    test "terminate/3 after a state enter call that ends by #{how}" do
      assert compare("""
             isolated(fn ->
               Process.flag(:trap_exit, true)
               {:ok, p} = :gen_statem.start_link(EnterM, {self(), #{inspect(unquote(how))}}, [])
               r = :gen_statem.call(p, :go)
               receive do {:EXIT, ^p, _} -> :ok end
               {r, receive do {:terminated, s, n} -> {s, n} end}
             end)
             """) == [:same]
    end
  end

  @tag :full
  test "Process.info/2 of a process arrives behind the exit signal sent to it" do
    assert compare("""
           isolated(fn ->
             me = self()
             p = spawn(fn -> Process.register(self(), :r13_k); send(me, :up); receive do :never -> :ok end end)
             receive do :up -> :ok end
             before = Process.info(p, :registered_name)
             Process.exit(p, :shutdown)
             {before, Process.info(p, :registered_name), :erlang.process_info(p, :registered_name)}
           end)
           """) == [:same]
  end

  test "link/1 to the linked peer of a process that ended, after its DOWN" do
    assert compare(
             """
             isolated(fn ->
               Process.flag(:trap_exit, true)
               me = self()
               q = spawn(fn ->
                 p = spawn_link(fn -> receive do :go -> exit(:shutdown) end end)
                 send(me, {:p, p})
                 receive do :ping -> send(me, :pong) end
               end)
               p = receive do {:p, p} -> p end
               r = Process.monitor(p)
               send(p, :go)
               receive do {:DOWN, ^r, _, _, _} -> :ok end
               Process.link(q)
               receive do {:EXIT, ^q, x} -> x end
             end)
             """,
             async_signals: true
           ) == [:same]
  end

  test "ets:setopts/2 with an option twice" do
    exprs = [
      ~S|t = :ets.new(:t, []); :ets.setopts(t, [{:heir, self(), 1}, {:heir, :none}])|,
      ~S|t = :ets.new(:t, []); :ets.setopts(t, [{:heir, :none}, {:heir, :none}])|,
      ~S|t = :ets.new(:t, []); {:ets.setopts(t, []), :ets.setopts(t, [{:heir, :none}]), :ets.setopts(t, {:heir, self(), 1}), :ets.info(t, :heir) == self()}|
    ]

    assert Fuzz.compare(exprs) == List.duplicate(:same, length(exprs))
  end

  @tag :full
  test "a '$gen_call' whose from is no {pid, tag} stops the check" do
    assert [unsupported: reason] =
             compare("""
             isolated(fn ->
               {:ok, p} = GenServer.start_link(RawSrv, [])
               send(p, {:"$gen_call", :weird, :x})
               GenServer.call(p, :dump)
             end)
             """)

    assert reason =~ "$gen_call"
  end
end
