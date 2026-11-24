# What the model puts around the UNMODIFIED Phoenix.Tracker.Shard: a model
# of Phoenix.PubSub written in Elixir, stubs for the clock and for process
# links, an application callback module, and a driver.

# Phoenix.PubSub for a cluster of shards: who is subscribed, and forwarding.
# A node's name is the registered name of its shard.
defmodule Fix.Net do
  use GenServer

  def init(_), do: {:ok, []}

  def handle_call({:subscribe, node}, _from, subs),
    do: {:reply, :ok, Enum.sort([node | List.delete(subs, node)])}

  def handle_call({:unsubscribe, node}, _from, subs), do: {:reply, :ok, List.delete(subs, node)}
  def handle_call(:sync, _from, subs), do: {:reply, :ok, subs}

  def handle_cast({:broadcast, from, msg}, subs) do
    Enum.each(subs, fn node -> if node != from, do: send(node, msg) end)
    {:noreply, subs}
  end

  def handle_cast({:direct, to, msg}, subs) do
    if Enum.member?(subs, to), do: send(to, msg)
    {:noreply, subs}
  end
end

defmodule Fix.ShardStubs do
  # Phoenix.PubSub; the pubsub server's name is the node's name
  def node_name(pubsub), do: pubsub
  def subscribe(pubsub, _topic, _opts), do: GenServer.call(:net, {:subscribe, pubsub}, :infinity)
  def unsubscribe(pubsub, _topic), do: GenServer.call(:net, {:unsubscribe, pubsub}, :infinity)

  def broadcast_from!(pubsub, _from, _topic, msg),
    do: GenServer.cast(:net, {:broadcast, pubsub, msg})

  def direct_broadcast!(to, _pubsub, _topic, msg), do: GenServer.cast(:net, {:direct, to, msg})

  # heartbeats are triggered by the driver, not by a timer
  def send_after(_pid, _msg, _time), do: :timer
  def send_stuttered_heartbeat(_pid, _interval), do: :timer

  # no process dies in these scenarios
  def flag(:trap_exit, true), do: false
  def link(_pid), do: true
  def unlink(_pid), do: true

  # values the shard never compares
  def make_ref, do: :ref
  def random_ref, do: "ref"
  def namespaced_topic(shard_name), do: shard_name
  def unique_vsn, do: 1
  def now_ms, do: 0
end

# The application: folds every diff it is handed, as a presence client does.
# Metadata is kept as the shard reports it (the generated refs are constant
# in the model, see the stubs).
defmodule Fix.ShardTracker do
  def init(_opts), do: {:ok, []}

  def handle_diff(diff, seen) do
    {joins, leaves} = Map.get(diff, "room", {[], []})
    {:ok, Enum.sort((seen ++ joins) -- leaves)}
  end
end

defmodule Fix.ShardDriver do
  @topic "room"

  # One heartbeat period of a shard, and everything that follows from it.
  defp beat(shard) do
    send(shard, :heartbeat)
    settle(shard)
  end

  # FIFO mailboxes: a shard that answers a call has handled what was sent to
  # it before; the same for the network. Twice round covers a request and
  # its answer.
  defp settle(shard) do
    _ = GenServer.call(shard, :replicas, :infinity)
    round()
    round()
  end

  defp round do
    :ok = GenServer.call(:net, :sync, :infinity)
    _ = GenServer.call(:owner, :replicas, :infinity)
    _ = GenServer.call(:peer, :replicas, :infinity)
    _ = GenServer.call(:obs, :replicas, :infinity)
    :ok
  end

  defp deaf(shard), do: GenServer.call(shard, :unsubscribe, :infinity)
  defp hear(shard), do: GenServer.call(shard, :resubscribe, :infinity)

  defp replace(pid, :retrack, :first),
    do: GenServer.call(:owner, {:untrack, pid, @topic, "k"}, :infinity)

  defp replace(pid, :retrack, :final),
    do: GenServer.call(:owner, {:track, pid, @topic, "k", %{n: 3}}, :infinity)

  defp replace(pid, :update, :first),
    do: GenServer.call(:owner, {:update, pid, @topic, "k", %{n: 2}}, :infinity)

  defp replace(pid, :update, :final),
    do: GenServer.call(:owner, {:update, pid, @topic, "k", %{n: 3}}, :infinity)

  # The sequence of the T1 issue draft.
  def t1(variant, healthy_rounds) do
    pid = self()
    # every shard has started and subscribed once it answers
    round()
    # everybody learns of everybody
    beat(:owner)
    beat(:peer)
    beat(:obs)

    # 1. the owner tracks "k". The peer hears it, the observer does not.
    :ok = deaf(:obs)
    {:ok, _} = GenServer.call(:owner, {:track, pid, @topic, "k", %{n: 1}}, :infinity)
    beat(:owner)

    # 2. the owner replaces the tag of "k". Nobody hears that heartbeat.
    :ok = deaf(:peer)
    _ = replace(pid, variant, :first)
    beat(:owner)

    # 3. the peer tracks a presence of its own, the owner gives "k" its
    #    final tag, and the observer hears both heartbeats.
    :ok = deaf(:owner)
    {:ok, _} = GenServer.call(:peer, {:track, pid, @topic, "peer-own", %{}}, :infinity)
    _ = replace(pid, variant, :final)
    :ok = hear(:obs)
    beat(:peer)
    beat(:owner)

    # 4. nothing is lost from here on
    :ok = hear(:peer)
    :ok = hear(:owner)
    beat(:obs)
    healthy(healthy_rounds)
  end

  # The second finding: no race, one lost heartbeat. The observer hears the
  # first tag of "k", misses its replacement, and hears the final tag.
  def stale(variant, healthy_rounds) do
    pid = self()
    round()
    beat(:owner)
    beat(:peer)
    beat(:obs)

    :ok = deaf(:peer)
    {:ok, _} = GenServer.call(:owner, {:track, pid, @topic, "k", %{n: 1}}, :infinity)
    beat(:owner)

    :ok = deaf(:obs)
    _ = replace(pid, variant, :first)
    beat(:owner)

    {:ok, _} = GenServer.call(:peer, {:track, pid, @topic, "peer-own", %{}}, :infinity)
    _ = replace(pid, variant, :final)
    :ok = hear(:obs)
    beat(:owner)

    :ok = hear(:peer)
    healthy(healthy_rounds)
  end

  defp healthy(rounds) do
    Enum.each(List.duplicate(:round, rounds), fn _ ->
      beat(:owner)
      beat(:peer)
      beat(:obs)
    end)

    :done
  end
end
