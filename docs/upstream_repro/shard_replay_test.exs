# Deterministic reproduction of two problems in Phoenix.Tracker.State.merge/3,
# written against phoenix_pubsub 8ebb24e. Self-contained: put it under test/
# and run
#
#     mix test test/phoenix/tracker/shard_replay_test.exs --exclude clustered
#
# Three real Phoenix.Tracker.Shard processes run in one VM, each behind its
# own Phoenix.PubSub whose adapter hands outgoing messages to the test.
# The test delivers or drops every message itself, so there are no sleeps
# and no dependence on scheduling.
#
# Expected today: 4 failures (the tests that state the correct behaviour),
# 2 passes (the controls).

defmodule Phoenix.Tracker.ShardReplay do
  @moduledoc """
  Three real `Phoenix.Tracker.Shard` processes in one VM, each behind its
  own `Phoenix.PubSub` whose adapter hands every outgoing message to the
  calling test process instead of the network. The test then decides, one
  message at a time, what is delivered and in which order. Nothing sleeps,
  and the order of messages is the test's (with one reservation, below):

    * a shard's periodic heartbeat is triggered by sending it `:heartbeat`
      (its own timer is set to 46 days. The shard starts its first one
      at a random moment within a quarter of the period, from zero on:
      that it fires during a run of this test is very unlikely, about 1
      in 10^9 per shard and second, and not impossible),
    * after every trigger or delivery the shard is asked for its state, so
      everything it sent in response has been collected before the next step.

  Differences from a real cluster, all in the transport: the three shards
  have different registered names (one VM), so a message for node X is
  dispatched on X's own topic; and messages pass through this process.
  The shard, state, clock and delta code run unmodified.
  """


  @topic "room"
  # the longest a timer can be set to is 2^32 - 1 ms
  @period 4_000_000_000

  defmodule Transport do
    @moduledoc false
    # Implements the Phoenix.PubSub.Adapter callbacks.

    def child_spec(opts) do
      %{id: opts[:adapter_name], start: {__MODULE__, :start_link, [opts]}, type: :worker}
    end

    def start_link(opts) do
      :persistent_term.put({__MODULE__, opts[:adapter_name]}, {opts[:node], opts[:router]})
      :ignore
    end

    def node_name(adapter_name), do: adapter_name |> config() |> elem(0)

    def broadcast(adapter_name, _topic, message, _dispatcher) do
      {node, router} = config(adapter_name)
      send(router, {:transport, node, :all, message})
      :ok
    end

    def direct_broadcast(adapter_name, to, _topic, message, _dispatcher) do
      {node, router} = config(adapter_name)
      send(router, {:transport, node, to, message})
      :ok
    end

    defp config(adapter_name), do: :persistent_term.get({__MODULE__, adapter_name})
  end

  defmodule Tracker do
    @moduledoc false
    # The application's side of Phoenix.Tracker: it is handed every diff.
    def init(opts), do: {:ok, Map.new(opts)}

    def handle_diff(diff, state) do
      send(state.report_to, {:diff, state.node, diff})
      {:ok, state}
    end
  end

  @doc """
  Starts the shards for `nodes` and lets them learn of each other (one
  heartbeat from each, delivered to all). Returns the world: a map that
  the other functions take and return.
  """
  def start(nodes, opts \\ []) do
    for node <- nodes do
      {:ok, _} =
        Phoenix.PubSub.Supervisor.start_link(
          name: pubsub(node),
          adapter: Transport,
          node: node,
          router: self(),
          pool_size: 1
        )

      {:ok, _} =
        Phoenix.Tracker.Shard.start_link(
          Tracker,
          [report_to: self(), node: node],
          [
            name: tracker(node),
            shard_number: 0,
            pubsub_server: pubsub(node),
            broadcast_period: @period,
            down_period: 4 * @period,
            permdown_period: 8 * @period,
            clock_sample_periods: 1
          ] ++ opts
        )
    end

    world = %{nodes: nodes, log: [], seen: Map.new(nodes, &{&1, []})}

    Enum.reduce(nodes, world, fn node, world ->
      {world, sent} = heartbeat(world, node)
      deliver_all(world, sent)
    end)
    |> Map.put(:log, [])
  end

  def stop(world) do
    for node <- world.nodes do
      shard = Process.whereis(shard(node))
      Process.unlink(shard)
      GenServer.stop(shard)
      sup = Process.whereis(Module.concat(pubsub(node), "Supervisor"))
      Process.unlink(sup)
      Supervisor.stop(sup)
    end

    :ok
  end

  def pubsub(node), do: :"replay_pubsub_#{node}"
  def tracker(node), do: :"replay_#{node}"
  def shard(node), do: Phoenix.Tracker.Shard.name_for_number(tracker(node), 0)

  # -- operations on a node ---------------------------------------------

  def track(world, node, pid, key, meta) do
    {:ok, _ref} = Phoenix.Tracker.Shard.track(shard(node), pid, @topic, key, meta)
    step(world, node, {:track, node, key, meta}) |> elem(0)
  end

  def untrack(world, node, pid, key) do
    :ok = Phoenix.Tracker.Shard.untrack(shard(node), pid, @topic, key)
    step(world, node, {:untrack, node, key}) |> elem(0)
  end

  def update(world, node, pid, key, meta) do
    {:ok, _ref} = Phoenix.Tracker.Shard.update(shard(node), pid, @topic, key, meta)
    step(world, node, {:update, node, key, meta}) |> elem(0)
  end

  @doc "One heartbeat period of `node`. Returns {world, messages it sent}."
  def heartbeat(world, node) do
    send(Process.whereis(shard(node)), :heartbeat)
    step(world, node, {:heartbeat, node})
  end

  @doc "Delivers one message. Returns {world, messages the receiver sent in response}."
  def deliver(world, %{to: to, message: message} = envelope) do
    :ok = Phoenix.PubSub.local_broadcast(pubsub(to), "phx_presence:#{shard(to)}", message)
    step(world, to, {:deliver, describe(envelope)})
  end

  @doc "Loses messages."
  def drop(world, envelopes),
    do: %{world | log: Enum.reverse(Enum.map(envelopes, &{:drop, describe(&1)})) ++ world.log}

  @doc "Puts a marker into the log."
  def note(world, text), do: %{world | log: [{:note, text} | world.log]}

  @doc "Delivers messages in the given order, and whatever is sent in response, to the end."
  def deliver_all(world, []), do: world

  def deliver_all(world, [envelope | rest]) do
    {world, sent} = deliver(world, envelope)
    deliver_all(world, rest ++ sent)
  end

  # -- observations -----------------------------------------------------

  @doc "The public read: Phoenix.Tracker.Shard.list/2, as {key, meta} without the generated refs."
  def list(node) do
    shard(node)
    |> Phoenix.Tracker.Shard.list(@topic)
    |> Enum.map(fn {key, meta} -> {key, plain(meta)} end)
    |> Enum.sort()
  end

  def keys(node), do: node |> list() |> Enum.map(&elem(&1, 0))

  @doc "What the joins and leaves handed to the application add up to."
  def seen(world, node), do: world.seen[node]

  def clocks(node) do
    state = :sys.get_state(shard(node))
    state.presences |> Phoenix.Tracker.State.clocks() |> elem(1)
  end

  @doc "Rows in the shard's pid index and in its value table."
  def table_rows(node) do
    state = :sys.get_state(shard(node))
    {length(:ets.tab2list(state.presences.pids)), length(:ets.tab2list(state.presences.values))}
  end

  def log(world), do: Enum.reverse(world.log)

  def find(envelopes, from, to, kind),
    do: Enum.find(envelopes, &(&1.from == from and &1.to == to and &1.kind == kind))

  # -- internals --------------------------------------------------------

  # The shard has handled everything sent to it once it answers a call;
  # what it sent meanwhile is then in this process's mailbox.
  defp step(world, node, event) do
    _ = :sys.get_state(shard(node))
    sent = Enum.flat_map(drain_transport(), &envelopes(&1, world.nodes))
    world = Enum.reduce(drain_diffs(), world, &fold_diff/2)
    {%{world | log: [event | world.log]}, sent}
  end

  defp drain_transport do
    receive do
      {:transport, from, to, message} -> [{from, to, message} | drain_transport()]
    after
      0 -> []
    end
  end

  defp drain_diffs do
    receive do
      {:diff, node, diff} -> [{node, diff} | drain_diffs()]
    after
      0 -> []
    end
  end

  defp envelopes({from, :all, message}, nodes),
    do: for(to <- nodes, to != from, do: envelope(from, to, message))

  defp envelopes({from, to, message}, _nodes), do: [envelope(from, to, message)]

  defp envelope(from, to, message),
    do: %{from: from, to: to, kind: elem(message, 1), message: message}

  defp describe(%{from: from, to: to, kind: kind}), do: {kind, from, to}

  defp fold_diff({node, diff}, world) do
    {joins, leaves} = Map.get(diff, @topic, {[], []})
    pairs = fn list -> Enum.map(list, fn {key, meta} -> {key, plain(meta)} end) end
    seen = Enum.sort((world.seen[node] ++ pairs.(joins)) -- pairs.(leaves))

    %{
      world
      | seen: Map.put(world.seen, node, seen),
        log: [{:diff, node, pairs.(joins), pairs.(leaves)} | world.log]
    }
  end

  defp plain(meta), do: Map.drop(meta, [:phx_ref, :phx_ref_prev])
end

defmodule Phoenix.Tracker.ShardReplayTest do
  use ExUnit.Case, async: false
  alias Phoenix.Tracker.ShardReplay, as: R

  @all [{"k", %{n: 3}}, {"peer-own", %{}}]

  setup do
    previous = Logger.level()
    Logger.configure(level: :none)
    on_exit(fn -> Logger.configure(level: previous) end)
  end

  defp presence, do: spawn(fn -> Process.sleep(:infinity) end)

  defp replace(w, pid, :retrack, :first), do: R.untrack(w, :owner, pid, "k")
  defp replace(w, pid, :retrack, :final), do: R.track(w, :owner, pid, "k", %{n: 3})
  defp replace(w, pid, :update, :first), do: R.update(w, :owner, pid, "k", %{n: 2})
  defp replace(w, pid, :update, :final), do: R.update(w, :owner, pid, "k", %{n: 3})

  # Thirty heartbeat periods of every node with nothing lost. A shard with
  # nothing new stays silent for ten periods before it sends its clock.
  defp healthy(w) do
    Enum.reduce(1..30, w, fn _, w ->
      Enum.reduce(w.nodes, w, fn node, w ->
        {w, sent} = R.heartbeat(w, node)
        R.deliver_all(w, sent)
      end)
    end)
  end

  defp final(w) do
    result = %{
      lists: Map.new(w.nodes, &{&1, R.list(&1)}),
      seen: Map.new(w.nodes, &{&1, R.seen(w, &1)}),
      clocks: w.nodes |> Enum.map(&R.clocks/1) |> Enum.uniq()
    }

    R.stop(w)
    result
  end

  # `first` is whose transfer_ack the observer handles first; everything
  # else is identical.
  defp lost_presence(first, variant) do
    w = R.start([:owner, :peer, :obs])
    pid = presence()

    # 1. the owner tracks "k". The peer hears it, the observer does not.
    w = R.track(w, :owner, pid, "k", %{n: 1})
    {w, sent} = R.heartbeat(w, :owner)
    {w, []} = R.deliver(w, R.find(sent, :owner, :peer, :heartbeat))
    w = R.drop(w, [R.find(sent, :owner, :obs, :heartbeat)])

    # 2. the owner replaces the tag of "k". Nobody hears that heartbeat.
    w = replace(w, pid, variant, :first)
    {w, sent} = R.heartbeat(w, :owner)
    w = R.drop(w, sent)

    # 3. the peer tracks a presence of its own, the owner gives "k" its
    #    final tag, and the observer hears both heartbeats.
    w = R.track(w, :peer, presence(), "peer-own", %{})
    w = replace(w, pid, variant, :final)
    {w, from_peer} = R.heartbeat(w, :peer)
    {w, from_owner} = R.heartbeat(w, :owner)
    {w, []} = R.deliver(w, R.find(from_owner, :owner, :obs, :heartbeat))
    {w, []} = R.deliver(w, R.find(from_peer, :peer, :obs, :heartbeat))
    w = R.drop(w, [R.find(from_owner, :owner, :peer, :heartbeat)])
    w = R.drop(w, [R.find(from_peer, :peer, :owner, :heartbeat)])

    # 4. nothing is lost from here on. The observer's next period: it asks
    #    the owner and the peer for a transfer, and both answer.
    {w, sent} = R.heartbeat(w, :obs)
    {w, [ack_peer]} = R.deliver(w, R.find(sent, :obs, :peer, :transfer_req))
    {w, [ack_owner]} = R.deliver(w, R.find(sent, :obs, :owner, :transfer_req))

    # THE RACE: two messages from different senders to the observer.
    acks = if first == :peer, do: [ack_peer, ack_owner], else: [ack_owner, ack_peer]

    w =
      Enum.reduce(acks, w, fn ack, w ->
        {w, []} = R.deliver(w, ack)
        w
      end)

    final(healthy(w))
  end

  # No race here: the observer hears the first tag of "k", misses the
  # heartbeat in which the owner replaces it, and hears the next one.
  defp stale_notification(variant) do
    w = R.start([:owner, :peer, :obs])
    pid = presence()

    w = R.track(w, :owner, pid, "k", %{n: 1})
    {w, sent} = R.heartbeat(w, :owner)
    {w, []} = R.deliver(w, R.find(sent, :owner, :obs, :heartbeat))
    w = R.drop(w, [R.find(sent, :owner, :peer, :heartbeat)])

    w = replace(w, pid, variant, :first)
    {w, sent} = R.heartbeat(w, :owner)
    w = R.drop(w, sent)

    w = R.track(w, :peer, presence(), "peer-own", %{})
    w = replace(w, pid, variant, :final)
    {w, sent} = R.heartbeat(w, :owner)
    {w, []} = R.deliver(w, R.find(sent, :owner, :obs, :heartbeat))
    w = R.drop(w, [R.find(sent, :owner, :peer, :heartbeat)])

    final(healthy(w))
  end

  for variant <- [:retrack, :update] do
    test "#{variant}: every node lists a live presence, peer's transfer_ack handled first" do
      r = lost_presence(:peer, unquote(variant))
      assert [_same_clock_everywhere] = r.clocks
      assert r.lists == %{owner: @all, peer: @all, obs: @all}
    end

    test "#{variant}: control, owner's transfer_ack handled first" do
      r = lost_presence(:owner, unquote(variant))
      assert [_same_clock_everywhere] = r.clocks
      assert r.lists == %{owner: @all, peer: @all, obs: @all}
    end

    test "#{variant}: the diffs handed to handle_diff/2 add up to what is listed" do
      r = stale_notification(unquote(variant))
      assert r.lists == %{owner: @all, peer: @all, obs: @all}
      assert r.seen.obs == r.lists.obs
    end
  end
end
