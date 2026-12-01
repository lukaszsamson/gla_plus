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
