defmodule GlaPlus.Step69ModelsTest do
  @moduledoc """
  Review round 10 (GEMINI): where the model is written by hand and not
  translated, it was wrong in three places. Each was run on the BEAM
  first; each case here is compared with it.

    * `:global.del_lock/2` took the lock away from every process that
      held it under that requester id; the BEAM takes the caller's.
    * `Registry.unregister/2` left the caller linked to the registry.
    * A registry forgot a process the moment it ended. The BEAM's hears
      of it later, and `lookup/2`, `keys/2` and `count/1` show the entry
      until then (23 times in 3,000 on this machine).
    * A value thrown by a callback of a gen_statem is its result, as it
      is for a gen_server; `{Timeout, :cancel}` is an action.

  Looked at and right as it was: `:pg.join/3` of a process that has
  ended is `:ok` on the BEAM too, and the member is listed until the
  scope hears of the end.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @statem ~S"""
    defmodule Door do
      @behaviour :gen_statem
      def callback_mode, do: :handle_event_function
      def init(:throw), do: throw({:ok, :closed, 10})
      def init(n), do: {:ok, :closed, n}
      def handle_event({:call, from}, :bump, _s, d), do: throw({:keep_state, d + 1, [{:reply, from, :thrown}]})
      def handle_event({:call, from}, :get, s, d), do: {:keep_state_and_data, [{:reply, from, {s, d}}]}
      def handle_event({:call, from}, :arm, _s, _d), do: {:keep_state_and_data, [{:reply, from, :ok}, {:state_timeout, 50, :t}, {{:timeout, :n}, 50, :t}]}
      def handle_event({:call, from}, :disarm, _s, _d), do: {:keep_state_and_data, [{:reply, from, :ok}, {:state_timeout, :cancel}, {{:timeout, :n}, :cancel}]}
      def handle_event(_timeout, :t, _s, d), do: {:next_state, :fired, d}
    end
  """

  @tag :full
  test ":global.del_lock/2 takes the caller's lock and nobody else's" do
    source = """
    isolated(fn ->
      me = self()
      a = :global.set_lock({:fz_res, :req}, [node()], 0)
      spawn(fn ->
        x = :global.set_lock({:fz_res, :req}, [node()], 0)
        y = :global.del_lock({:fz_res, :req}, [node()])
        send(me, {:second, x, y})
        receive do :stop -> :ok end
      end)
      b = receive do {:second, x, y} -> {x, y} end
      spawn(fn -> send(me, {:third, :global.set_lock({:fz_res, :other}, [node()], 0)}); receive do :stop -> :ok end end)
      c = receive do {:third, x} -> x end
      spawn(fn -> :global.del_lock({:fz_res, :req}, [node()]); send(me, :fourth); receive do :stop -> :ok end end)
      receive do :fourth -> :ok end
      spawn(fn -> send(me, {:fifth, :global.set_lock({:fz_res, :other}, [node()], 0)}); receive do :stop -> :ok end end)
      d = receive do {:fifth, x} -> x end
      :global.del_lock({:fz_res, :req}, [node()])
      {a, b, c, d}
    end)
    """

    assert Fuzz.Proc.compare([source]) == [:same]
  end

  test "Registry.unregister/2 of the last key unlinks; the registry's end then leaves the process alone" do
    source = """
    isolated(fn ->
      me = self()
      {:ok, reg} = Registry.start_link(keys: :duplicate, name: :fz_reg)
      Process.unlink(reg)
      spawn(fn ->
        l0 = length(elem(Process.info(self(), :links), 1))
        {:ok, _} = Registry.register(:fz_reg, :a, 1)
        {:ok, _} = Registry.register(:fz_reg, :b, 1)
        l1 = length(elem(Process.info(self(), :links), 1))
        :ok = Registry.unregister(:fz_reg, :a)
        l2 = length(elem(Process.info(self(), :links), 1))
        :ok = Registry.unregister(:fz_reg, :b)
        l3 = length(elem(Process.info(self(), :links), 1))
        send(me, {:links, l0, l1, l2, l3})
        receive do :stop -> :ok end
        send(me, :still_here)
      end) |> then(fn pid ->
        links = receive do {:links, a, b, c, d} -> {a, b, c, d} end
        Process.exit(reg, :kill)
        r = Process.monitor(reg)
        receive do {:DOWN, ^r, _, _, _} -> :ok end
        send(pid, :stop)
        {links, receive do :still_here -> :alive end}
      end)
    end)
    """

    assert Fuzz.Proc.compare([source]) == [:same]
  end

  @tag :full
  test "a registry hears of a process's end later: the entry is seen or not, a new owner takes the key" do
    seen = """
    isolated(fn ->
      me = self()
      {:ok, _} = Registry.start_link(keys: :unique, name: :fz_reg2)
      {pid, ref} = spawn_monitor(fn -> Registry.register(:fz_reg2, :k, 1); send(me, :registered); receive do :stop -> :ok end end)
      receive do :registered -> :ok end
      send(pid, :stop)
      receive do {:DOWN, ^ref, _, _, _} -> :ok end
      {Registry.lookup(:fz_reg2, :k) != [], Registry.count(:fz_reg2)}
    end)
    """

    taken = """
    isolated(fn ->
      me = self()
      {:ok, _} = Registry.start_link(keys: :unique, name: :fz_reg3)
      {pid, ref} = spawn_monitor(fn -> Registry.register(:fz_reg3, :k, 1); send(me, :registered); receive do :stop -> :ok end end)
      receive do :registered -> :ok end
      send(pid, :stop)
      receive do {:DOWN, ^ref, _, _, _} -> :ok end
      r = Registry.register(:fz_reg3, :k, 2)
      {elem(r, 0), Registry.lookup(:fz_reg3, :k) == [{self(), 2}]}
    end)
    """

    # (the first has a race on the BEAM: its outcome is one of the model's)
    assert Fuzz.Proc.compare([seen], race: true) == [:same]
    assert Fuzz.Proc.compare([taken]) == [:same]
  end

  @tag :full
  test "gen_statem: a thrown result, in init/1 too; {Timeout, :cancel}" do
    statements = [
      """
      isolated(fn ->
        {:ok, s} = :gen_statem.start_link(Door, :throw, [])
        {:gen_statem.call(s, :bump), :gen_statem.call(s, :get)}
      end)
      """,
      """
      isolated(fn ->
        {:ok, s} = :gen_statem.start_link(Door, 0, [])
        :ok = :gen_statem.call(s, :arm)
        :ok = :gen_statem.call(s, :disarm)
        Process.sleep(200)
        :gen_statem.call(s, :get)
      end)
      """
    ]

    results = Fuzz.Proc.compare(statements, helpers: @statem)
    bad = for {s, r} <- Enum.zip(statements, results), r != :same, do: {s, r}
    assert bad == []
  end
end
