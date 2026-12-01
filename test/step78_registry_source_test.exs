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
  the check. A name by `{:via, Registry, _}` stops it too: the kernel
  looks such a name up in the entries of the model. Each program here is compared with the BEAM. The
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

  # (the kernel finds the process of a :via name in the entries of the
  # model's registry; with the source they are rows of an ETS table)
  test "a name by :via stops the check" do
    source = """
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: :unique, name: :fz_q2)
      {:ok, _} = GenServer.start_link(Named, 7, name: {:via, Registry, {:fz_q2, :server}})
    end)
    """

    assert [{:unsupported, reason}] =
             Fuzz.Proc.compare([source], helpers: @helpers, registry: :source, spawns: 7)

    assert reason =~ "registry: :source"
  end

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

  test "a registry that is not there" do
    same("""
    isolated(fn ->
      {try do Registry.lookup(:fz_none, :k) rescue e in ArgumentError -> e.message end,
       try do Registry.register(:fz_none, :k, 1) rescue e in ArgumentError -> e.message end,
       try do Registry.count(:fz_none) rescue e in ArgumentError -> e.message end}
    end)
    """)
  end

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
