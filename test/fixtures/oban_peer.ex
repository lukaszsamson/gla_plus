# What surrounds the election of Oban.Peers.Global and is not the election.
defmodule Fix.ObanStub do
  # :telemetry.span/3 runs the function and returns its result
  def span(_event, _meta, fun) do
    {result, _stop_meta} = fun.()
    result
  end

  # Oban.Notifier.listen/2 and notify/3: nobody is told
  def listen(_name, _channels), do: :ok
  def notify(_conf, _channel, _payload), do: :ok

  # Oban.Backoff.jitter/2 without the random part
  def jitter(time, _opts), do: time

  # A notifier that reaches the peers the configuration names, the sender
  # included, with the payload as it is after Oban's JSON round trip
  # (string keys; the instance name is what `inspect/1` gives for `Oban`).
  def relay(conf, :leader, payload) do
    message =
      case payload do
        %{down: _name} -> %{"down" => conf.label}
        %{lock: node} -> %{"lock" => node}
      end

    for pid <- conf.listeners, do: send(pid, {:notification, :leader, message})
    :ok
  end

  def inspect_name(_name), do: "Oban"
end

# One client beside each peer, on the peer's node. An election is what the
# peer's own timer sends it: the message `:election`; `leader?/1` after it
# is answered when the election is over.
defmodule Fix.ObanClient do
  @compile {:no_warn_undefined, Oban.Peers.Global}

  def elect(peer) do
    send(peer, :election)
    Oban.Peers.Global.leader?(peer)
  end

  # one election after the other: left, then right
  def elect_then_tell(peer, other) do
    result = elect(peer)
    send(other, :go)
    result
  end

  def elect_when_told(peer) do
    receive do: (:go -> :ok)
    elect(peer)
  end

  # the left client cuts the connection; an election on each side
  def partition(peer, other) do
    first = Oban.Peers.Global.leader?(peer)
    true = Node.disconnect(node(other))
    {first, elect(peer)}
  end

  def partitioned(peer) do
    first = Oban.Peers.Global.leader?(peer)
    await_alone()
    {first, elect(peer)}
  end

  # the same, then the left client reconnects and each side has one more
  # election, in any order
  def partition_and_heal(peer, other) do
    {first, split} = partition(peer, other)
    true = Node.connect(node(other))
    send(other, :healed)
    {first, split, elect(peer)}
  end

  def partitioned_and_healed(peer) do
    {first, split} = partitioned(peer)
    receive do: (:healed -> :ok)
    {first, split, elect(peer)}
  end

  # A smaller run to the same place: the right peer is started when the
  # left one is the leader, so the run has one beginning.
  # After the heal each side has one election: `:together` in any order,
  # `:in_turn` the left one first and the right one when that is over.
  def lead_partition_heal(peer, other, order) do
    true = Oban.Peers.Global.leader?(peer)
    send(other, {:go, self()})
    receive do: (:started -> :ok)
    true = Node.disconnect(node(other))
    split = elect(peer)
    true = Node.connect(node(other))

    case order do
      :together ->
        send(other, :healed)
        {split, elect(peer)}

      :in_turn ->
        healed = elect(peer)
        send(other, :healed)
        {split, healed}
    end
  end

  def join_partition_heal(state) do
    left = receive do: ({:go, pid} -> pid)
    {:ok, peer} = GenServer.start(Oban.Peers.Global, state)
    false = Oban.Peers.Global.leader?(peer)
    send(left, :started)
    await_alone()
    split = elect(peer)
    receive do: (:healed -> :ok)
    {split, elect(peer)}
  end

  def start_leader(peer, other) do
    true = Oban.Peers.Global.leader?(peer)
    send(other, :go)
    :ok
  end

  def disconnect_leader(leader) do
    receive do: (:watching -> :ok)
    Node.disconnect(node(leader))
  end

  def elect_on_loss(state, leader, third) do
    receive do: (:go -> :ok)
    {:ok, peer} = GenServer.start(Oban.Peers.Global, state)
    false = Oban.Peers.Global.leader?(peer)
    :ok = :net_kernel.monitor_nodes(true)
    send(third, :watching)
    receive do: ({:nodedown, _} -> :ok)

    if node(leader) in Node.list() do
      :still_connected
    else
      elected = elect(peer)
      true = Node.connect(node(leader))
      true = Node.connect(node(third))
      :ok = :global.sync()
      {elected, Oban.Peers.Global.leader?(peer)}
    end
  end

  defp await_alone do
    if Node.list() != [], do: await_alone()
  end

  # the left peer is stopped (terminate/2 runs), then the right one elects
  def stop_peer(peer, other) do
    was_leader = Oban.Peers.Global.leader?(peer)
    :ok = GenServer.stop(peer)
    send(other, :go)
    was_leader
  end

  # the right client only watches: no election of its own making
  def watch(peer) do
    receive do: (:go -> :ok)
    Oban.Peers.Global.leader?(peer)
  end
end

defmodule Fix.ObanProps do
  def leader?(view, name) do
    case Map.get(view.state, name) do
      %{leader?: true} -> view.alive[name]
      _ -> false
    end
  end

  # invariant: never two leaders at once
  def at_most_one_leader(view), do: not (leader?(view, :lpeer) and leader?(view, :rpeer))

  # finally: one leader, not two and not none
  def exactly_one_leader(view), do: leader?(view, :lpeer) != leader?(view, :rpeer)

  def right_leads(view), do: leader?(view, :rpeer)

  # the same from what the clients were told (a peer started during the
  # run has no entry in view.state): {during the partition, after the heal}
  def reports(view), do: {view.result.lcli, view.result.rcli}

  def no_two_after_reconnect(view) do
    case view.result.rcli do
      {:ok, {_, true}} -> not (view.connected and leader?(view, :lpeer))
      _ -> true
    end
  end

  def one_reported_leader(view) do
    case reports(view) do
      {{:ok, {_, left}}, {:ok, {_, right}}} -> left != right
      _ -> false
    end
  end

  def no_two_reported_leaders(view) do
    case reports(view) do
      {{:ok, {_, left}}, {:ok, {_, right}}} -> not (left and right)
      _ -> false
    end
  end

  # a leader that was stopped has a successor
  def right_leads_if_left_led(view) do
    view.result.lcli != {:ok, true} or leader?(view, :rpeer)
  end

  # observe: what each instance reports at the end
  def leaders(view), do: {leader?(view, :lpeer), leader?(view, :rpeer)}

  # observe: the clients' results beside it
  def story(view), do: {view.result.lcli, view.result.rcli, leaders(view)}
end
