# For a real node only (never part of a model): the two modules of Oban
# that Oban.Peers.Global calls and that are not compiled here, with the
# functions it uses. Telemetry is the real one.
defmodule Oban.Notifier do
  def listen(_name, _channels), do: :ok
  def notify(_conf, _channel, _payload), do: :ok
end

defmodule Oban.Backoff do
  def jitter(time, _opts), do: time
end

# Starts the unmodified peer on a real node (without a link: the caller
# is a short-lived process of `:peer.call`) and runs elections the way
# the peer's timer does.
defmodule Fix.ObanPeerRun do
  @compile {:no_warn_undefined, Oban.Peers.Global}

  def start(node_name) do
    # an interval the run never reaches: every election is one the test asks for
    state =
      struct!(Oban.Peers.Global, conf: %{name: Oban, node: node_name}, interval: 3_600_000)

    {:ok, pid} = GenServer.start(Oban.Peers.Global, state, name: :oban_peer)
    Oban.Peers.Global.leader?(pid)
  end

  def leader?, do: Oban.Peers.Global.leader?(:oban_peer)

  def elect do
    send(:oban_peer, :election)
    leader?()
  end

  def stop, do: GenServer.stop(:oban_peer)

  # the locks the node's own lock server has: [{resource, requester}]
  def locks do
    for {resource, requester, _pids} <- :ets.tab2list(:global_locks), do: {resource, requester}
  end
end

# For three real nodes with connect_all: true (GlaPlus.ThreeNodes): the
# programs of "a cut by a third node can leave two leaders after the mesh
# heals" (test/step87_oban_peer_test.exs).
defmodule Fix.ObanThree do
  alias Fix.ObanPeerRun, as: Run

  defp until(fun, n \\ 200) do
    cond do
      fun.() -> :ok
      n == 0 -> :timeout
      true -> Process.sleep(10) && until(fun, n - 1)
    end
  end

  # the leader, and whether it still leads when the mesh is whole again
  def leader(b, _c) do
    true = Run.start("left")
    send(b, :go)
    receive do: (:healed -> :ok)
    :ok = :global.sync()
    Run.leader?()
  end

  # loses the leader's node, is elected, and brings the nodes together
  def elector(a, c) do
    receive do: (:go -> :ok)
    false = Run.start("right")
    send(c, :watching)
    :ok = until(fn -> node(a) not in Node.list() and Run.locks() == [] end)
    elected = Run.elect()
    true = Node.connect(node(a))
    true = Node.connect(node(c))
    :ok = :global.sync()
    :ok = until(fn -> length(Node.list()) == 2 end)
    :ok = :global.sync()
    send(a, :healed)
    Process.sleep(300)
    {elected, Run.leader?()}
  end

  def cutter(a, _b) do
    receive do: (:watching -> :ok)
    Node.disconnect(node(a))
  end
end
