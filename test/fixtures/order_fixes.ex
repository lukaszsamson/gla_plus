defmodule Fix.OrderFixes do
  @moduledoc false
  # Programs of step 196: the order of what a death sends, and nodes.

  # ---- several messages of one death (A6)

  # two named tables of one owner, their heir is the caller
  def heirs do
    me = self()

    spawn(fn ->
      :ets.new(:order_zz, [:named_table, {:heir, me, :one}])
      :ets.new(:order_aa, [:named_table, {:heir, me, :two}])
    end)

    {transfer(), transfer()}
  end

  # an own table, one that was given to the owner, and one made after it
  def heirs_given do
    me = self()

    p =
      spawn(fn ->
        :ets.new(:order_zz, [:named_table, {:heir, me, :own_1}])
        send(me, :ready)

        receive do
          {:"ETS-TRANSFER", _, _, :take} -> :ok
        end

        :ets.new(:order_aa, [:named_table, {:heir, me, :own_2}])
      end)

    t = :ets.new(:order_mm, [:named_table, {:heir, me, :given}])

    receive do
      :ready -> :ok
    end

    :ets.give_away(t, p, :take)
    {transfer(), transfer(), transfer()}
  end

  # the tables go to an heir that ends too: in the order it got them
  def heirs_twice do
    me = self()

    q =
      spawn(fn ->
        receive do
          {:"ETS-TRANSFER", t, _, _} -> :ets.setopts(t, {:heir, me, t})
        end

        receive do
          {:"ETS-TRANSFER", t, _, _} -> :ets.setopts(t, {:heir, me, t})
        end
      end)

    spawn(fn ->
      :ets.new(:order_zz, [:named_table, {:heir, q, 1}])
      :ets.new(:order_aa, [:named_table, {:heir, q, 2}])
    end)

    {transfer(), transfer()}
  end

  defp transfer do
    receive do
      {:"ETS-TRANSFER", _, _, data} -> data
    end
  end

  # monitors with tags of their own
  def tags do
    p = spawn(&wait/0)
    :erlang.monitor(:process, p, tag: :zz)
    :erlang.monitor(:process, p, tag: :aa)
    send(p, :go)
    {tag(), tag()}
  end

  defp tag do
    receive do
      {tag, _, :process, _, _} -> tag
    end
  end

  def wait do
    receive do
      :go -> :ok
    end
  end

  # ---- several monitors of one process (B2)

  def monitors do
    p = spawn(&wait/0)
    r1 = Process.monitor(p)
    r2 = Process.monitor(p)
    r3 = Process.monitor(p)
    send(p, :go)
    {which(r1, r2, r3), which(r1, r2, r3), which(r1, r2, r3)}
  end

  # (of a process of another node)
  def far_monitors(_other) do
    receive do
      {:watch, p} ->
        r1 = Process.monitor(p)
        r2 = Process.monitor(p)
        r3 = Process.monitor(p)
        send(p, :go)
        {which(r1, r2, r3), which(r1, r2, r3), which(r1, r2, r3)}
    end
  end

  def far_watched(other) do
    p = spawn(&wait/0)
    send(other, {:watch, p})
    :ok
  end

  defp which(r1, r2, r3) do
    receive do
      {:DOWN, ^r1, _, _, _} -> 1
      {:DOWN, ^r2, _, _, _} -> 2
      {:DOWN, ^r3, _, _, _} -> 3
    end
  end

  # ---- a table and the life of its owner (B3)

  def owner(parent) do
    :ets.new(:order_tab, [:named_table, :public])
    send(parent, :ready)
    wait()
  end

  # the owner is not there any more: is its table?
  def table_after_alive, do: until_dead(owner_ready())

  defp until_dead(p) do
    if Process.alive?(p), do: until_dead(p), else: :ets.info(:order_tab, :size)
  end

  def table_after_whereis, do: until_unnamed(owner_ready())

  defp until_unnamed(p) do
    if Process.whereis(:order_owner) == p,
      do: until_unnamed(p),
      else: :ets.info(:order_tab, :size)
  end

  # a call says that the owner is dead
  def table_after_call do
    p = owner_ready()

    try do
      GenServer.call(p, :hi)
    catch
      :exit, _ -> :ets.info(:order_tab, :size)
    end
  end

  # (nobody else looks at the table: without shared_ets)
  def name_again do
    make_again(owner_ready())
  end

  defp make_again(p) do
    if Process.alive?(p) do
      make_again(p)
    else
      try do
        :ets.new(:order_tab, [:named_table])
      rescue
        ArgumentError -> :taken
      end
    end
  end

  # the table goes to an heir: the message is behind what the owner sent
  def heir_behind do
    me = self()

    spawn(fn ->
      :ets.new(:order_tab, [:named_table, :public, {:heir, me, :mine}])
      send(me, {:tell, :first})
    end)

    {told(), told()}
  end

  defp told do
    receive do
      {:tell, x} -> x
      {:"ETS-TRANSFER", _, _, data} -> {data, :ets.info(:order_tab, :owner) == self()}
    end
  end

  defp owner_ready do
    me = self()
    p = spawn(fn -> owner(me) end)

    receive do
      :ready -> :ok
    end

    Process.register(p, :order_owner)
    send(p, :go)
    p
  end

  # ---- the name of a process, and what is asked next (A10)

  def info_then_alive do
    p = spawn(fn -> Process.register(self(), :order_named) end)
    a = Process.info(p, :registered_name)
    b = Process.alive?(p)
    {a, b}
  end

  # ---- nodes

  # nodeup comes before what the other node sends over the connection (B1)
  def news(other) do
    :ok = :net_kernel.monitor_nodes(true)
    send(other, :watching)
    {next(), next(), next()}
  end

  def reconnects(other) do
    receive do
      :watching -> :ok
    end

    n = node(other)
    true = Node.disconnect(n)
    true = Node.connect(n)
    send(other, :hi)
    :sent
  end

  defp next do
    receive do
      {:nodeup, _} -> :nodeup
      {:nodedown, _} -> :nodedown
      m -> m
    end
  end

  # the noproc of a monitor of a name nobody has (A12)
  def says(other) do
    send(other, :m)
    :said
  end

  def nobody(other) do
    r = Process.monitor({:order_nobody, node(other)})

    receive do
      :m -> :m_first
      {:DOWN, ^r, _, _, :noproc} -> :noproc_first
    end
  end

  # three nodes, and a cut (A11: listed as an assumption)
  def cuts(b, _c), do: Node.disconnect(node(b))
  def rests(_, _), do: :ok

  # an address on a node that is not one of the nodes (E8)
  @nowhere :"nowhere@127.0.0.1"
  def call_nowhere(_other \\ nil) do
    GenServer.call({:order_nobody, @nowhere}, :hi)
  catch
    :exit, {reason, _} -> reason
  end

  def monitor_nowhere(_other \\ nil) do
    r = Process.monitor({:order_nobody, @nowhere})

    receive do
      {:DOWN, ^r, :process, who, reason} -> {who, reason}
    end
  end

  def send_nowhere(_other \\ nil), do: send({:order_nobody, @nowhere}, :hi)
  def cast_nowhere(_other \\ nil), do: GenServer.cast({:order_nobody, @nowhere}, :hi)

  # the group leader a run starts with is of the node (E9)
  def leader(_other), do: node(Process.group_leader()) == node()

  # ... each node has its own
  def leaders(other) do
    send(other, {:leader, Process.group_leader()})

    receive do
      {:leader, l} -> {l == Process.group_leader(), node(l) == node(other)}
    end
  end

  # ... and a process that a request of another node starts has the caller's
  def leader_of_worker(other), do: :erpc.call(node(other), __MODULE__, :leader_node, []) == node()
  def leader_node, do: node(Process.group_leader())

  # ---- timers: only for the text of the assumption
  def timer do
    Process.send_after(self(), :t, 10)

    receive do
      :t -> :t
    end
  end
end
