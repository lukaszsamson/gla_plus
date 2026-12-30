defmodule Fix.Plan do
  def node_client(other) do
    Process.register(self(), :worker)
    table = :ets.new(:items, [:named_table])
    :ets.insert(table, {:node, node()})
    :persistent_term.put(:worker_site, node())
    receive do: (:ready -> :ok)
    ref = Process.monitor(other)
    send(other, :request)
    true = Node.disconnect(node(other))
    reason = receive do: ({:DOWN, ^ref, :process, ^other, why} -> why)
    peers = Node.list()
    true = Node.connect(node(other))
    send(other, :finish)
    {reason, peers, local_worker?(), :ets.lookup(table, :node)}
  end

  def node_worker(client) do
    Process.register(self(), :worker)
    table = :ets.new(:items, [:named_table])
    :ets.insert(table, {:node, node()})
    :persistent_term.put(:worker_site, node())
    send(client, :ready)
    receive do: (:finish -> :ok)
    delivered = receive do: (:request -> true), after: (0 -> false)
    {delivered, local_worker?(), :ets.lookup(table, :node)}
  end

  defp local_worker?,
    do: Process.whereis(:worker) == self() and :persistent_term.get(:worker_site) == node()

  def reconnect_by_name(peer) do
    site = node(peer)
    address = {:missing, site}
    true = Node.disconnect(site)
    before = GenServer.whereis(address)
    send(address, :request)
    {before == address, Node.list() == [site]}
  end

  def pg_publisher(reader) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:ready -> :ok)
    :ok = :pg.join(:team, :workers, self())
    send(reader, :joined)
    receive do: (:read -> :ok)
    :ok = :pg.leave(:team, :workers, self())
    send(reader, :left)
    :pg.get_local_members(:team, :workers)
  end

  def pg_reader(publisher) do
    {:ok, _} = :pg.start_link(:team)
    send(publisher, :ready)
    receive do: (:joined -> :ok)
    seen = :pg.get_members(:team, :workers) == [publisher]
    send(publisher, :read)
    receive do: (:left -> :ok)

    {seen, :pg.get_members(:team, :workers) == [publisher],
     :pg.get_local_members(:team, :workers)}
  end

  def pg_anchor(reader) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    send(reader, :ready)
    receive do: (:done -> :ok)
  end

  def pg_reconnect(publisher) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    receive do: (:ready -> :ok)
    pg_wait(publisher, true)
    true = Node.disconnect(node(publisher))
    pg_wait(publisher, false)
    local = :pg.get_local_members(:team, :workers)
    true = Node.connect(node(publisher))
    pg_wait(publisher, true)
    send(publisher, :done)
    local == [self()]
  end

  defp pg_wait(pid, expected) do
    if pid in :pg.get_members(:team, :workers) != expected, do: pg_wait(pid, expected)
  end

  def lock_on_peer(peer) do
    true = :global.set_lock({:resource, :owner}, [node(peer)], 0)
    send(peer, :locked)
    :ok
  end

  def lock_after_disconnect(owner) do
    receive do: (:locked -> :ok)
    true = Node.disconnect(node(owner))
    :global.set_lock({:resource, :local}, [node()], 0)
  end

  def timed_lock_owner(client) do
    true = :global.set_lock({:resource, :owner}, [node()], 0)
    send(client, :locked)
    Process.sleep(125)
    :global.del_lock({:resource, :owner}, [node()])
  end

  def retry_lock(owner) do
    receive do: (:locked -> :ok)
    :global.set_lock({:resource, :other}, [node(owner)], 1)
  end

  def wait_for_lock(owner) do
    receive do: (:locked -> :ok)
    :global.set_lock({:resource, :other}, [node(owner)])
  end

  def race_lock(peer), do: :global.set_lock({:resource, self()}, [node(), node(peer)], 0)

  def lock_owner(client) do
    true = :global.set_lock({:resource, :owner}, [node()], 0)
    send(client, :locked)
    receive do: (:done -> :ok)
  end

  def lock_client(owner) do
    receive do: (:locked -> :ok)
    refused = :global.set_lock({:resource, :other}, [node(), node(owner)], 0)
    local = :global.set_lock({:resource, :local}, [node()], 0)
    remote = :global.set_lock({:resource, :owner}, [node(owner)], 0)
    send(owner, :done)
    {refused, local, remote}
  end

  def reconnect_lock(holder) do
    receive do: (:locked -> :ok)
    true = Node.disconnect(node(holder))
    refused = :global.set_lock({:resource, :second}, [node(holder)], 0)
    peers = Node.list()
    send(holder, :done)
    {refused, peers}
  end

  def global_owner(client) do
    :yes = :global.register_name({:team, 1}, self())
    :no = :global.register_name(:another_name, self())
    send(client, :registered)
    receive do: (:hello -> :ok)
  end

  def global_client(owner) do
    receive do: (:registered -> :ok)
    ^owner = GenServer.whereis({:global, {:team, 1}})
    :no = :global.register_name({:team, 1}, self())
    :yes = :global.register_name(:client, self())
    [:client, {:team, 1}] = Enum.sort(:global.registered_names())
    :ok = :global.unregister_name(:client)
    ^owner = :global.send({:team, 1}, :hello)
    :yes = :global.re_register_name({:team, 1}, self())
    mine = :global.whereis_name({:team, 1}) == self()
    :ok = :global.unregister_name({:team, 1})
    {mine, :global.whereis_name({:team, 1})}
  end

  def partition_owner(peer), do: partition_owner(peer, &:global.random_notify_name/3)

  def default_owner(peer), do: partition_owner(peer, {:global, :random_exit_name})

  def custom_owner(peer) do
    partition_owner(peer, fn name, remote, local ->
      Process.sleep(1)
      send(remote, {:resolved, name, local, node()})
      remote
    end)
  end

  defp partition_owner(peer, method) do
    :yes = :global.register_name(:team, self(), method)
    send(peer, :registered)
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(peer))
    receive do: (:done -> :ok)
  end

  def partition_challenger(owner) do
    registered = register_during_partition(owner, self())

    if registered == :yes do
      receive do: ({:global_name_conflict, :team} -> :ok)
    end

    result = :global.whereis_name(:team)
    send(owner, :done)
    {registered, result == owner}
  end

  def custom_challenger(owner) do
    registered = register_during_partition(owner, self())

    if registered == :yes do
      receive do: ({:resolved, :team, ^owner, site} when site == node(owner) -> :ok)
    end

    result = :global.whereis_name(:team)
    send(owner, :done)
    {registered, result == self()}
  end

  def default_challenger(owner) do
    {pid, ref} = spawn_monitor(fn -> receive do: (:stop -> :ok) end)
    registered = register_during_partition(owner, pid)

    if registered == :yes do
      receive do: ({:DOWN, ^ref, :process, ^pid, :killed} -> :ok)
    else
      send(pid, :stop)
      receive do: ({:DOWN, ^ref, :process, ^pid, :normal} -> :ok)
    end

    send(owner, :done)
    {registered, :global.whereis_name(:team) == owner}
  end

  defp register_during_partition(owner, candidate) do
    receive do: (:registered -> :ok)
    send(owner, :ready)
    await_name_removal()

    # `:no` when this registration connected the nodes again (the name
    # server still listed the other node: its nodedown can come after the
    # name is gone) and the owner's name came back first
    with :yes <- :global.register_name(:team, candidate) do
      true = Node.connect(node(owner))
      :ok = :global.sync()
      :yes
    end
  end

  defp await_name_removal do
    if :global.whereis_name(:team) != :undefined, do: await_name_removal()
  end

  # For real nodes: the three challengers with the nodedown of the
  # owner's node late. Its connection ends with a DOWN for each monitor
  # over it, in the order of the monitors, and then a nodedown: with a
  # few hundred thousand monitors made after the name server's own, the name
  # is gone some milliseconds before the name server hears that the node
  # is. A challenger that waits for the conflict while both nodes have its
  # own process under the name is let go: no conflict is to come.
  def late_partition_challenger(owner) do
    late(owner, &partition_challenger/1, fn me, _ -> send(me, {:global_name_conflict, :team}) end)
  end

  def late_custom_challenger(owner) do
    late(owner, &custom_challenger/1, fn me, _ ->
      send(me, {:resolved, :team, owner, node(owner)})
    end)
  end

  def late_default_challenger(owner) do
    late(owner, &default_challenger/1, fn _, holder -> Process.exit(holder, :kill) end)
  end

  defp late(owner, challenger, let_go) do
    await_name()
    me = self()

    spawn(fn ->
      for _ <- 1..300_000, do: Process.monitor(owner)
      send(me, :monitors)
      receive do: (:never -> :ok)
    end)

    receive do: (:monitors -> :ok)

    helper = spawn(fn -> let_go(me, owner, let_go, 0) end)
    result = challenger.(owner)
    send(helper, :finished)
    receive do: ({:late, how} -> {how, result})
  end

  # (for a second, since a message can be there that the challenger has
  # not taken yet)
  defp let_go(me, owner, let_go, times) do
    receive do
      :finished -> send(me, {:late, :finished})
    after
      50 ->
        holder = stuck_with(me, owner)

        cond do
          holder == nil ->
            let_go(me, owner, let_go, 0)

          times < 20 ->
            let_go(me, owner, let_go, times + 1)

          true ->
            let_go.(me, holder)
            receive do: (:finished -> :ok)
            send(me, {:late, :stuck})
        end
    end
  end

  # the process that both nodes have under the name, if it is of this node
  # and the challenger waits for a conflict (in one of the functions above,
  # which have one argument)
  defp stuck_with(me, owner) do
    with [status: :waiting, current_function: {__MODULE__, _, 1}] <-
           Process.info(me, [:status, :current_function]),
         here when is_pid(here) and node(here) == node() <- :global.whereis_name(:team),
         ^here <- :erpc.call(node(owner), :global, :whereis_name, [:team]) do
      here
    else
      _ -> nil
    end
  catch
    # (the link went meanwhile)
    :error, {:erpc, _} -> nil
  end

  defp await_name do
    if :global.whereis_name(:team) == :undefined, do: await_name()
  end

  def lock_disconnect_race(client) do
    true = :global.set_lock({:resource, :owner}, [node()], 0)
    send(client, :locked)
    receive do: (:request -> :ok)
    Node.disconnect(node(client))
    :ok
  end

  def lock_reply_race(owner) do
    receive do: (:locked -> :ok)
    send(owner, :request)
    :global.set_lock({:resource, :client}, [node(owner)], 0)
  end

  def named_server do
    name = {:global, {:team, 1}}
    {:ok, pid} = GenServer.start(Fix.Counter, 42, name: name)
    {:error, {:already_started, ^pid}} = GenServer.start(Fix.Counter, 0, name: name)
    value = GenServer.call(name, :read)
    GenServer.stop(name)
    {value, GenServer.whereis(name)}
  end

  def idle, do: :ok

  def start_worker, do: {self(), spawn(fn -> :ok end)}

  def saw_worker(view) do
    case view.history do
      [{:start, child, creator}, {:exit, child, :normal}] ->
        view.result.c1 == {:ok, {creator, child}}

      _ ->
        false
    end
  end
end
