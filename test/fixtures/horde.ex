# The receiving end of Horde.Cluster.set_members/2. Keep the updates
# the listener actually sent, before any CRDT would merge them.
defmodule Fix.HordeCluster do
  use GenServer

  @impl true
  def init(client), do: {:ok, client}

  @impl true
  def handle_call({:set_members, members}, _from, client) do
    send(client, {:members, members})
    {:reply, :ok, client}
  end
end

defmodule Fix.HordeClient do
  def result(view), do: {view.result.alice, view.result.bob}
  def idle(_), do: :ok

  defp start do
    {:ok, _} = GenServer.start(Fix.HordeCluster, self(), name: :cluster)
    {:ok, listener} = GenServer.start(Horde.NodeListener, :cluster)
    :ok = GenServer.cast(listener, :initial_set)
    members()
  end

  defp members do
    receive do
      {:members, rows} -> Enum.sort(rows)
    end
  end

  def observe_cut(b, _c) do
    initial = start()
    send(b, :ready)
    {initial, members()}
  end

  def cut(_a, c) do
    receive do: (:ready -> :ok)
    Node.disconnect(node(c))
  end

  def idle(_, _), do: :ok

  def partition(peer) do
    initial = start()
    true = Node.disconnect(node(peer))
    down = members()
    true = Node.connect(node(peer))
    {initial, down, members()}
  end

  def reconnect(peer) do
    initial = start()
    true = Node.disconnect(node(peer))
    true = Node.connect(node(peer))
    {initial, members(), members()}
  end

  # control: takes for granted that the update for a nodedown is without
  # the peer
  def reconnect_strict(peer) do
    initial = start()
    true = Node.disconnect(node(peer))
    true = Node.connect(node(peer))
    [{:cluster, _}] = members()
    {initial, members()}
  end
end
