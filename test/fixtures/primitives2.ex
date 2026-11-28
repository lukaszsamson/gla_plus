# ETS tables between processes, and the Registry model, one small program
# each. The result on the BEAM is the expected one.
defmodule Fix.Prim2.Srv do
  use GenServer
  def start(name, n), do: GenServer.start(__MODULE__, n, name: name)
  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}
end

defmodule Fix.Prim2 do
  defp bad(fun) do
    try do
      fun.()
    rescue
      ArgumentError -> :badarg
    end
  end

  # a process that makes a table, says so, and waits to be told to end
  defp maker(opts, heir \\ nil) do
    me = self()

    spawn(fn ->
      opts = if heir, do: [{:heir, heir, :inherited} | opts], else: opts
      t = :ets.new(:prim2, opts)
      :ets.insert(t, {:k, 1})
      send(me, {:table, t})

      receive do
        :stop -> :ok
        {:give, to} -> :ets.give_away(t, to, :given)
      end
    end)
  end

  defp down(pid) do
    ref = Process.monitor(pid)
    receive(do: ({:DOWN, ^ref, _, _, _} -> :ok))
  end

  # ---- ETS ----------------------------------------------------------------
  def owner_dies do
    pid = maker([:public])
    t = receive(do: ({:table, t} -> t))
    before = :ets.lookup(t, :k)
    send(pid, :stop)
    down(pid)
    {before, :ets.info(t), bad(fn -> :ets.lookup(t, :k) end)}
  end

  def heir_inherits do
    pid = maker([:public], self())
    t = receive(do: ({:table, t} -> t))
    send(pid, :stop)

    receive do
      {:"ETS-TRANSFER", ^t, ^pid, data} ->
        {data, :ets.lookup(t, :k), :ets.info(t, :owner) == self(), :ets.insert(t, {:mine, 2})}
    end
  end

  def give_away do
    pid = maker([:protected])
    t = receive(do: ({:table, t} -> t))
    refused = bad(fn -> :ets.insert(t, {:x, 0}) end)
    send(pid, {:give, self()})

    receive do
      {:"ETS-TRANSFER", ^t, ^pid, data} ->
        {refused, data, :ets.insert(t, {:x, 1}), Enum.sort(:ets.tab2list(t))}
    end
  end

  def protected_table do
    pid = maker([:protected])
    t = receive(do: ({:table, t} -> t))

    r =
      {:ets.lookup(t, :k), bad(fn -> :ets.insert(t, {:k, 2}) end),
       bad(fn -> :ets.delete(t, :k) end)}

    send(pid, :stop)
    r
  end

  def private_table do
    pid = maker([:private])
    t = receive(do: ({:table, t} -> t))
    r = {bad(fn -> :ets.lookup(t, :k) end), bad(fn -> :ets.insert(t, {:k, 2}) end)}
    send(pid, :stop)
    r
  end

  def named_table do
    t = :ets.new(:prim2_named, [:named_table])
    again = bad(fn -> :ets.new(:prim2_named, [:named_table]) end)
    :ets.insert(:prim2_named, {:a, 1})
    r = :ets.lookup(:prim2_named, :a)
    :ets.delete(:prim2_named)
    gone = bad(fn -> :ets.lookup(:prim2_named, :a) end)
    t2 = :ets.new(:prim2_named, [:named_table])
    {t, again, r, gone, t2, :ets.tab2list(t2)}
  end

  def kinds do
    s = :ets.new(:s, [:set])
    b = :ets.new(:b, [:bag])
    o = :ets.new(:o, [:ordered_set])
    for t <- [s, b, o], do: :ets.insert(t, [{2, :x}, {1, :y}, {2, :z}])

    {Enum.sort(:ets.tab2list(s)), Enum.sort(:ets.tab2list(b)), :ets.tab2list(o), :ets.first(o),
     :ets.last(o), :ets.lookup(b, 2) |> Enum.sort(), :ets.info(b, :size),
     :ets.insert_new(s, {2, :n}), :ets.insert_new(s, {3, :n})}
  end

  def lookups do
    t = :ets.new(:l, [:set])
    :ets.insert(t, {:k, 1, :two})

    {:ets.lookup_element(t, :k, 3), bad(fn -> :ets.lookup_element(t, :none, 2) end),
     :ets.member(t, :k), :ets.member(t, :none), :ets.update_element(t, :k, {2, 5}),
     :ets.update_element(t, :none, {2, 5}), :ets.lookup(t, :k),
     :ets.delete_object(t, {:k, 0, :two}), :ets.delete_object(t, {:k, 5, :two}),
     :ets.info(t, :size)}
  end

  def selects do
    t = :ets.new(:sel, [:ordered_set])
    :ets.insert(t, for(i <- 1..4, do: {i, rem(i, 2)}))

    {:ets.select(t, [{{:"$1", 0}, [], [:"$1"]}]),
     :ets.select(t, [{{:"$1", :"$2"}, [{:>, :"$1", 2}], [{{:"$2", :"$1"}}]}]),
     :ets.match_object(t, {:_, 1}),
     :ets.select_delete(t, [{{:"$1", :_}, [{:<, :"$1", 3}], [true]}]), :ets.tab2list(t)}
  end

  # ---- Registry -------------------------------------------------------------
  defp registrar(reg, key, value) do
    me = self()

    spawn(fn ->
      send(me, {:registered, match?({:ok, _}, Registry.register(reg, key, value))})
      receive(do: (:stop -> :ok))
    end)
  end

  def unique_two_processes do
    {:ok, _} = Registry.start_link(keys: :unique, name: Fix.Prim2.U)
    a = registrar(Fix.Prim2.U, :k, :first)
    r1 = receive(do: ({:registered, r} -> r))
    b = registrar(Fix.Prim2.U, :k, :second)
    r2 = receive(do: ({:registered, r} -> r))
    who = Registry.lookup(Fix.Prim2.U, :k) == [{a, :first}]
    send(a, :stop)
    down(a)
    after_death = Registry.lookup(Fix.Prim2.U, :k)
    send(b, :stop)
    {r1, r2, who, after_death}
  end

  def duplicate_two_processes do
    {:ok, _} = Registry.start_link(keys: :duplicate, name: Fix.Prim2.D)
    {:ok, _} = Registry.register(Fix.Prim2.D, :k, :mine)
    a = registrar(Fix.Prim2.D, :k, :theirs)
    true = receive(do: ({:registered, r} -> r))
    both = Registry.lookup(Fix.Prim2.D, :k) |> Enum.map(&elem(&1, 1)) |> Enum.sort()
    :ok = Registry.unregister(Fix.Prim2.D, :k)
    left = Registry.lookup(Fix.Prim2.D, :k) == [{a, :theirs}]

    keys =
      {Registry.keys(Fix.Prim2.D, a), Registry.keys(Fix.Prim2.D, self()),
       Registry.count(Fix.Prim2.D)}

    send(a, :stop)
    {both, left, keys}
  end

  def via_name_freed do
    {:ok, _} = Registry.start_link(keys: :unique, name: Fix.Prim2.V)
    name = {:via, Registry, {Fix.Prim2.V, :srv}}
    {:ok, a} = Fix.Prim2.Srv.start(name, 1)
    first = GenServer.call(name, :get)
    again = Fix.Prim2.Srv.start(name, 2) == {:error, {:already_started, a}}
    :ok = GenServer.stop(a)
    {:ok, b} = Fix.Prim2.Srv.start(name, 3)
    {first, again, a != b, GenServer.call(name, :get), Registry.keys(Fix.Prim2.V, b)}
  end

  def registry_dies do
    Process.flag(:trap_exit, true)
    {:ok, reg} = Registry.start_link(keys: :unique, name: Fix.Prim2.R)
    {:ok, _} = Registry.register(Fix.Prim2.R, :k, 1)
    Process.exit(reg, :kill)
    receive(do: ({:EXIT, _, reason} -> reason))
  end

  def unknown_registry do
    {bad(fn -> Registry.register(Fix.Prim2.Nope, :k, 1) end),
     bad(fn -> Registry.lookup(Fix.Prim2.Nope, :k) end)}
  end
end
