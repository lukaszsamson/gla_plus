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
