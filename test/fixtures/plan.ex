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
