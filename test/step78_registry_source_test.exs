defmodule GlaPlus.Step78RegistrySourceTest do
  @moduledoc """
  `registry: :source` in a scenario: Elixir's own `Registry` is
  translated like the scenario's code, in place of the model written
  for the checker (item 3 of the plan of step 41). Its supervisor, its
  partition (a GenServer that traps exits and owns the tables) and the
  ETS tables are then part of what is explored.

  What it took: `Module.concat/2` of the registry's name and the names
  of the partition's tables (atoms that are in no code: the compiler
  adds them for every atom of the program), `:erlang.phash2/2` into one
  bucket, `:erlang.unique_integer/0,1` (1, 2, 3, ... in the order of
  the calls), `:ets.take/2`, and `spawn_opt:` of `GenServer.start_link`
  with settings of memory only.

  One partition: with more, the hash of a key decides, and that stops
  the check. For a name by `{:via, Registry, _}` the kernel reads the
  registry's own tables. Each program here is compared with the BEAM. The
  generators of step 75 run on both, the model and the source.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @helpers ~S"""
    defmodule Named do
      use GenServer
      def init(x), do: {:ok, x}
      def handle_call(:get, _from, x), do: {:reply, x, x}
    end

    def nap(n) do
      receive do
      after
        n -> :ok
      end
    end
  """

  defp same(source, opts \\ []) do
    assert Fuzz.Proc.compare([source], [helpers: @helpers, registry: :source, spawns: 7] ++ opts) ==
             [:same]
  end

  @tag :full
  test "register, lookup, keys, count, unregister, update_value: unique keys" do
    same("""
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: :unique, name: :fz_q1)
      {:ok, _} = Registry.register(:fz_q1, :a, 1)
      taken = match?({:error, {:already_registered, _}}, Registry.register(:fz_q1, :a, 2))
      {:ok, _} = Registry.register(:fz_q1, :b, 2)
      u = Registry.update_value(:fz_q1, :a, &(&1 + 10))
      l = for {_, v} <- Registry.lookup(:fz_q1, :a), do: v
      k = Enum.sort(Registry.keys(:fz_q1, self()))
      c = Registry.count(:fz_q1)
      :ok = Registry.unregister(:fz_q1, :a)
      {taken, u, l, k, c, Registry.lookup(:fz_q1, :a), Registry.count(:fz_q1)}
    end)
    """)
  end

  # (the kernel finds the process of a name by :via where Registry keeps
  # it, in the registry's tables, and a start with such a name writes
  # what Registry.register_name/2 writes)
  @tag :full
  test "a name by :via: a start, a second start, a call, the end of the process" do
    same("""
    isolated(fn ->
      Process.flag(:trap_exit, true)
      {:ok, _} = Registry.start_link(keys: :unique, name: :fz_q2)
      name = {:via, Registry, {:fz_q2, :server}}
      {:ok, p} = GenServer.start_link(Named, 7, name: name)
      again = match?({:error, {:already_started, ^p}}, GenServer.start_link(Named, 8, name: name))
      seen = {GenServer.call(name, :get), again, Registry.whereis_name({:fz_q2, :server}) == p,
              Registry.whereis_name({:fz_q2, :nobody}), Registry.keys(:fz_q2, p), GenServer.whereis(name) == p}
      :ok = GenServer.stop(name)
      nap(40)
      {:ok, p2} = GenServer.start_link(Named, 9, name: {:via, Registry, {:fz_q2, :server, :with_value}})
      {seen, Registry.lookup(:fz_q2, :server) == [{p2, :with_value}], GenServer.call(name, :get),
       try do GenServer.call({:via, Registry, {:fz_q2, :nobody}}, :get) catch :exit, {r, _} -> r end,
       Registry.count(:fz_q2)}
    end)
    """)
  end

  # Supervisor.start_link reaches the four-argument Erlang API. It passes
  # the whole name separately from the options, including the value to store.
  @tag :full
  test "a named :gen_server start releases a refused name and keeps an existing owner" do
    source = """
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: :unique, name: :fz_q9)
      name = {:via, Registry, {:fz_q9, :server, :value}}
      :ignore = :gen_server.start(name, Srv, :refuse, [])
      [] = Registry.lookup(:fz_q9, :server)
      {:ok, p} = :gen_server.start_link(name, Srv, 7, [])
      {:error, {:already_started, ^p}} =
        :gen_server.start({:via, Registry, {:fz_q9, :server}}, Srv, 8, [])
      [{^p, :value}] = Registry.lookup(:fz_q9, :server)
      seen = GenServer.call(name, :get)
      :ok = GenServer.stop(name)
      {seen, GenServer.whereis(name)}
    end)
    """

    for registry <- [:model, :source] do
      assert Fuzz.Proc.compare([source], registry: registry, spawns: 5) == [:same]
    end
  end

  test "a name by :via in a registry with duplicate keys, or in none, stops the check" do
    source = """
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: :duplicate, name: :fz_q8)
      GenServer.start_link(Named, 7, name: {:via, Registry, {:fz_q8, :server}})
    end)
    """

    assert [{:unsupported, reason}] =
             Fuzz.Proc.compare([source], helpers: @helpers, registry: :source, spawns: 7)

    assert reason =~ "not unique"
  end

  @tag :full
  test "dispatch/3 and metadata" do
    same("""
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: :duplicate, name: :fz_q3, meta: [m: 1])
      {:ok, _} = Registry.register(:fz_q3, :topic, :first)
      {:ok, _} = Registry.register(:fz_q3, :topic, :second)
      me = self()
      :ok = Registry.dispatch(:fz_q3, :topic, fn entries -> send(me, {:got, for({_, v} <- entries, do: v)}) end)
      :ok = Registry.dispatch(:fz_q3, :none, fn _ -> send(me, :never) end)
      :ok = Registry.put_meta(:fz_q3, :n, 2)
      got = receive do {:got, vs} -> Enum.sort(vs) end
      {got, Registry.meta(:fz_q3, :m), Registry.meta(:fz_q3, :n), Registry.meta(:fz_q3, :x)}
    end)
    """)
  end

  @tag :full
  test "a process with a key that crashes leaves the registry and its starter alone" do
    same("""
    isolated(fn ->
      {:ok, r} = Registry.start_link(keys: :unique, name: :fz_q4)
      me = self()
      {p, ref} = spawn_monitor(fn ->
        {:ok, _} = Registry.register(:fz_q4, :k, 1)
        send(me, :ready)
        receive do :go -> exit(:boom) end
      end)
      receive do :ready -> :ok end
      before = for {_, v} <- Registry.lookup(:fz_q4, :k), do: v
      send(p, :go)
      reason = receive do {:DOWN, ^ref, _, _, r} -> r end
      nap(40)
      {before, reason, Registry.lookup(:fz_q4, :k), Registry.count(:fz_q4), Process.alive?(r),
       match?({:ok, _}, Registry.register(:fz_q4, :k, 2))}
    end)
    """)
  end

  test "the registry ends with its starter; a process with a key is not taken along" do
    same("""
    isolated(fn ->
      me = self()
      {starter, ref} = spawn_monitor(fn ->
        {:ok, _} = Registry.start_link(keys: :unique, name: :fz_q5)
        send(me, :started)
        receive do :go -> exit(:shutdown) end
      end)
      receive do :started -> :ok end
      {:ok, _} = Registry.register(:fz_q5, :k, 1)
      send(starter, :go)
      receive do {:DOWN, ^ref, _, _, _} -> :ok end
      nap(40)
      {Process.whereis(:fz_q5),
       try do Registry.lookup(:fz_q5, :k) rescue e in ArgumentError -> e.message end}
    end)
    """)
  end

  @tag :full
  test "a registry that is not there" do
    same("""
    isolated(fn ->
      {try do Registry.lookup(:fz_none, :k) rescue e in ArgumentError -> e.message end,
       try do Registry.register(:fz_none, :k, 1) rescue e in ArgumentError -> e.message end,
       try do Registry.count(:fz_none) rescue e in ArgumentError -> e.message end}
    end)
    """)
  end

  @tag :full
  test "select/2 and match/3, which the model does not have" do
    same("""
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: :unique, name: :fz_q6)
      {:ok, _} = Registry.register(:fz_q6, :a, {1, :x})
      {:ok, _} = Registry.register(:fz_q6, :b, {2, :y})
      {Enum.sort(Registry.select(:fz_q6, [{{:"$1", :_, :"$2"}, [], [{{:"$1", :"$2"}}]}])),
       for({_, v} <- Registry.match(:fz_q6, :a, {1, :_}), do: v),
       Registry.match(:fz_q6, :a, {2, :_})}
    end)
    """)
  end

  @tag :full
  test "more than one partition stops the check" do
    source = """
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: :unique, name: :fz_q7, partitions: 2)
      Registry.register(:fz_q7, :a, 1)
    end)
    """

    assert [{:unsupported, _}] =
             Fuzz.Proc.compare([source], helpers: @helpers, registry: :source, spawns: 8)
  end
end
