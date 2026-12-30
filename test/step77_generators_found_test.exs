defmodule GlaPlus.Step77GeneratorsFoundTest do
  @moduledoc """
  What the wider generators of step 75 found, each compared with the
  BEAM:

    * `receive do after t -> ... end` with no clause stopped the check
      (Core Erlang has no look into the mailbox there, only the wait);
    * `repeat_state` of a gen_statem stopped the check: it is
      `keep_state` with the state enter call made once more;
    * (with them: a timeout with the time `:update`, which stopped
      the check)
    * with `clock: :quiet` the clock could move before a registry (or a
      `:pg` scope) had heard that a process ended: after a wait, a
      lookup could still show the key of a process long gone.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Fuzz, RealRuns}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @helpers ~S"""
    def nap(n) do
      receive do
      after
        n -> :ok
      end
    end

    defmodule Rp do
      @behaviour :gen_statem
      def callback_mode, do: [:state_functions, :state_enter]
      def init(_), do: {:ok, :a, []}
      def a(:enter, old, log), do: {:keep_state, [{:enter, old} | log], [{:state_timeout, 100, :late}]}
      def a({:call, from}, :get, log), do: {:keep_state_and_data, [{:reply, from, Enum.reverse(log)}]}
      def a(:cast, :again, log), do: {:repeat_state, [:again | log]}
      def a(:cast, :again_same, _log), do: :repeat_state_and_data
      def a(:cast, {:again, actions}, _log), do: {:repeat_state_and_data, actions}
      def a(type, content, log), do: {:keep_state, [{type, content} | log]}
    end

    defmodule Up do
      @behaviour :gen_statem
      def callback_mode, do: :handle_event_function
      def init(_), do: {:ok, :a, []}
      def handle_event({:call, from}, :get, _s, log), do: {:keep_state_and_data, [{:reply, from, Enum.reverse(log)}]}
      def handle_event(:cast, actions, _s, _log), do: {:keep_state_and_data, actions}
      def handle_event(type, content, _s, log), do: {:keep_state, [{type, content} | log]}
    end

    defmodule Rn do
      @behaviour :gen_statem
      def callback_mode, do: :handle_event_function
      def init(_), do: {:ok, :a, 0}
      def handle_event({:call, from}, :get, _s, n), do: {:keep_state_and_data, [{:reply, from, n}]}
      def handle_event(:cast, :again, _s, n), do: {:repeat_state, n + 1}
    end
  """

  defp same(source, opts \\ []),
    do: assert(compare(source, opts) == [:same])

  defp compare(source, opts), do: Fuzz.Proc.compare([source], [helpers: @helpers] ++ opts)

  test "a receive with a time and no clause waits, and takes no message" do
    same("""
    isolated(fn ->
      send(self(), :before)
      a = nap(20)
      b = receive do after 0 -> :at_once end
      c = try do nap(:soon) rescue e -> e.__struct__ end
      {a, b, c, receive do m -> m end}
    end)
    """)
  end

  @tag :timing
  test "repeat_state: the enter call once more, the state timeout started again" do
    # (it is asked again after 60 ms, and the timeout has 100)
    source = """
      isolated(fn ->
        {:ok, s} = :gen_statem.start_link(Rp, [], [])
        nap(60)
        :gen_statem.cast(s, :again)
        nap(60)
        :gen_statem.cast(s, :again_same)
        :gen_statem.cast(s, {:again, [{:next_event, :internal, :mark}]})
        nap(300)
        :gen_statem.call(s, :get)
      end)
    """

    RealRuns.on_time([:same], 20, fn -> compare(source, timer_fires: 6) end)
  end

  @tag :full
  test "repeat_state without state enter calls is keep_state" do
    same("""
    isolated(fn ->
      {:ok, s} = :gen_statem.start_link(Rn, [], [])
      :gen_statem.cast(s, :again)
      :gen_statem.cast(s, :again)
      :gen_statem.call(s, :get)
    end)
    """)
  end

  # (not found by a generator: the last thing of gen_statem's timeouts
  # that stopped the check; the generators have it since)
  @tag :full
  test "a timeout with the time :update: the content of the one that runs, or a timeout of 0" do
    same(
      """
      isolated(fn ->
        {:ok, s} = :gen_statem.start_link(Up, [], [])
        :gen_statem.cast(s, [{:state_timeout, 100, :first}, {{:timeout, :n}, 0, :zero}])
        :gen_statem.cast(s, [{:state_timeout, :update, :second}, {{:timeout, :n}, :update, :zero2}])
        :gen_statem.cast(s, [{{:timeout, :m}, :update, :nobody}, {:timeout, :update, :event}])
        nap(300)
        :gen_statem.call(s, :get)
      end)
      """,
      timer_fires: 4
    )
  end

  @tag :full
  test "a registry that is not there: the ArgumentError says so" do
    msg = fn call -> "try do #{call} rescue e in ArgumentError -> e.message end" end

    same("""
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: :duplicate, name: :fz_r8)
      {#{msg.("Registry.lookup(:fz_none, :k)")},
       #{msg.("Registry.register(:fz_none, :k, 1)")},
       #{msg.("Registry.unregister(:fz_none, :k)")},
       #{msg.("Registry.count(:fz_none)")},
       #{msg.("Registry.keys(:fz_none, self())")},
       #{msg.("Registry.update_value(:fz_none, :k, & &1)")},
       #{msg.("Registry.dispatch(:fz_none, :k, fn _ -> :ok end)")},
       #{msg.("Registry.meta(:fz_none, :k)")},
       #{msg.("Registry.put_meta(:fz_none, :k, 1)")},
       #{msg.("Registry.whereis_name({:fz_none, :k})")},
       #{msg.("Registry.update_value(:fz_r8, :k, & &1)")},
       #{msg.("Registry.whereis_name({:fz_r8, :k})")}}
    end)
    """)
  end

  test "after a wait, a registry and a pg scope have heard of a process that ended" do
    same(
      """
      isolated(fn ->
        {:ok, _} = Registry.start_link(keys: :duplicate, name: :fz_r7)
        {:ok, _} = :pg.start_link(:fz_pg7)
        me = self()
        {p, ref} = spawn_monitor(fn ->
          {:ok, _} = Registry.register(:fz_r7, :k, 1)
          :ok = :pg.join(:fz_pg7, :g, self())
          send(me, :ready)
          receive do :go -> exit(:boom) end
        end)
        receive do :ready -> :ok end
        before = {Registry.count(:fz_r7), length(:pg.get_members(:fz_pg7, :g))}
        send(p, :go)
        receive do {:DOWN, ^ref, _, _, r} -> r end
        nap(40)
        {before, Registry.lookup(:fz_r7, :k), Registry.count(:fz_r7), :pg.get_members(:fz_pg7, :g)}
      end)
      """,
      spawns: 6
    )
  end
end
