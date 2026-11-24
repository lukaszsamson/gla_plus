# Harness around the UNMODIFIED Phoenix.Tracker.State, Clock and
# DeltaGeneration from phoenix_pubsub. A replica is driven the way
# Phoenix.Tracker.Shard drives it (heartbeat deltas, delta generations,
# transfer request / ack), following the model-based test in
# phoenix_test/verification (tracker_replication_test.exs).
defmodule Fix.Tracker do
  alias Phoenix.Tracker.{State, Clock, DeltaGeneration}
  # compiled without phoenix_pubsub on the code path
  @compile {:no_warn_undefined, [State, Clock, DeltaGeneration]}

  # the shard's default delta generation sizes
  @sizes [100, 1000, 10_000]
  @topic "t"

  def new(name, table, peers) do
    st = State.new({name, 1}, table)
    st = Enum.reduce(peers, st, fn peer, st -> elem(State.replica_up(st, {peer, 1}), 0) end)
    %{name: name, st: st, deltas: [], pending: []}
  end

  def join(r, pid, key, meta), do: %{r | st: State.join(r.st, pid, @topic, key, meta)}
  def leave(r, pid, key), do: %{r | st: State.leave(r.st, pid, @topic, key)}

  # Shard.broadcast_delta_heartbeat/1
  def heartbeat(r) do
    clocks = State.clocks(r.st)

    if State.has_delta?(r.st) do
      delta = r.st.delta
      st = r.st |> State.reset_delta() |> State.compact()
      {%{r | st: st, deltas: push(r.deltas, st, delta)}, {:hb, delta, clocks}}
    else
      {r, {:hb, :empty, clocks}}
    end
  end

  # Shard.handle_info({:pub, :heartbeat, ...})
  def receive_hb(r, {:hb, :empty, clocks}),
    do: %{r | pending: Clock.append_clock(r.pending, clocks)}

  def receive_hb(r, {:hb, delta, clocks}) do
    {st, _joined, _left} = State.merge(r.st, delta)

    %{
      r
      | st: st,
        pending: Clock.append_clock(r.pending, clocks),
        deltas: push(r.deltas, st, delta)
    }
  end

  # Shard.request_transfer_from_replicas_needing_synced/1: whom to ask.
  def asks(r) do
    names =
      r.pending
      |> Clock.append_clock(State.clocks(r.st))
      |> Clock.clockset_replicas()
      |> Enum.filter(fn replica -> replica != {r.name, 1} end)
      |> Enum.map(fn {name, _vsn} -> name end)

    {%{r | pending: []}, names}
  end

  # Shard.handle_info({:pub, :transfer_req, ...}). The shard passes the
  # requester's bare node name, not its {name, vsn} replica.
  def answer(r, requester, requester_context),
    do: DeltaGeneration.extract(r.st, r.deltas, requester, requester_context)

  # Shard.handle_info({:pub, :transfer_ack, ...})
  def receive_ack(r, payload) do
    {st, _joined, _left} = State.merge(r.st, payload)
    %{r | st: st, deltas: push(r.deltas, r.st, payload)}
  end

  # Shard.push_delta_generation/2
  defp push(deltas, _parent, {%State{mode: :normal}, _}), do: deltas

  defp push(deltas, parent, %State{mode: :delta} = delta),
    do: DeltaGeneration.push(parent, deltas, delta, @sizes)

  def context(r), do: elem(State.clocks(r.st), 1)

  # keys of the presences this replica lists, in table order
  def view(r) do
    r.st |> State.online_list() |> Enum.map(fn {{_topic, _pid, key}, _meta, _tag} -> key end)
  end
end

# The finding's sequence in ONE process, so it can be compared with the BEAM
# step for step. `order` is the order in which the observer handles the two
# transfer acks; in the real system that is a race.
defmodule Fix.TrackerScript do
  alias Fix.Tracker, as: T

  def basics do
    pid = self()
    a = T.new(:a, :gla_trk_a, [:b])
    b = T.new(:b, :gla_trk_b, [:a])
    a = T.join(a, pid, "k", %{n: 1})
    a = T.join(a, pid, "j", %{n: 2})
    {a, hb} = T.heartbeat(a)
    b = T.receive_hb(b, hb)
    seen = {T.view(a), T.view(b), T.context(a), T.context(b)}
    a = T.leave(a, pid, "k")
    {a, hb} = T.heartbeat(a)
    b = T.receive_hb(b, hb)
    {seen, T.view(a), T.view(b), T.context(b)}
  end

  def transfer do
    pid = self()
    a = T.new(:a, :gla_trk_a, [:b])
    b = T.new(:b, :gla_trk_b, [:a])
    a = T.join(a, pid, "k", %{n: 1})
    {a, _lost} = T.heartbeat(a)
    a = T.join(a, pid, "j", %{n: 2})
    {a, hb} = T.heartbeat(a)
    b = T.receive_hb(b, hb)
    before = T.view(b)
    {b, asked} = T.asks(b)
    b = T.receive_ack(b, T.answer(a, :b, T.context(b)))
    {before, asked, T.view(b), T.context(b), T.context(a)}
  end

  def t1(order) do
    pid = self()
    owner = T.new(:owner, :gla_trk_owner, [:peer, :obs])
    peer = T.new(:peer, :gla_trk_peer, [:owner, :obs])
    obs = T.new(:obs, :gla_trk_obs, [:owner, :peer])

    # 1. the owner tracks "k". The peer hears it, the observer does not.
    owner = T.join(owner, pid, "k", %{n: 1})
    {owner, hb} = T.heartbeat(owner)
    peer = T.receive_hb(peer, hb)

    # 2. the owner replaces the tag of "k" (untrack). Nobody hears it.
    owner = T.leave(owner, pid, "k")
    {owner, _lost} = T.heartbeat(owner)

    # 3. the peer tracks a presence of its own (the owner misses it), the
    #    owner gives "k" its final tag, and the observer hears both.
    peer = T.join(peer, pid, "peer-own", %{})
    owner = T.join(owner, pid, "k", %{n: 3})
    {peer, hb_peer} = T.heartbeat(peer)
    {owner, hb_owner} = T.heartbeat(owner)
    obs = T.receive_hb(obs, hb_owner)
    obs = T.receive_hb(obs, hb_peer)

    # healthy network from here: the observer asks whoever it must
    {obs, asked} = T.asks(obs)
    ack_peer = T.answer(peer, :obs, T.context(obs))
    ack_owner = T.answer(owner, :obs, T.context(obs))

    obs =
      case order do
        :peer_first -> obs |> T.receive_ack(ack_peer) |> T.receive_ack(ack_owner)
        :owner_first -> obs |> T.receive_ack(ack_owner) |> T.receive_ack(ack_peer)
      end

    {asked, T.view(obs), T.view(owner), T.context(obs), T.context(owner)}
  end
end

# One replica as a process: a GenServer around Fix.Tracker, i.e. around the
# unmodified Phoenix.Tracker.State. Commands from the driver are calls, so
# the scripted part of a scenario is deterministic; transfer requests and
# acks are casts between replicas, as in the shard, and race.
defmodule Fix.Replica do
  use GenServer
  alias Fix.Tracker, as: T

  def init({name, table, peers}), do: {:ok, T.new(name, table, peers)}

  def handle_call({:join, key, meta}, {pid, _tag}, r),
    do: {:reply, :ok, T.join(r, pid, key, meta)}

  def handle_call({:leave, key}, {pid, _tag}, r), do: {:reply, :ok, T.leave(r, pid, key)}

  # The driver carries the heartbeat to whoever hears it.
  def handle_call(:heartbeat, _from, r) do
    {r, hb} = T.heartbeat(r)
    {:reply, hb, r}
  end

  def handle_call({:deliver, hb}, _from, r), do: {:reply, :ok, T.receive_hb(r, hb)}

  # End of a sampling window: ask the replicas that must be asked.
  def handle_call({:sample, owner, peer}, _from, r) do
    {r, names} = T.asks(r)
    request = {:transfer_req, self(), r.name, T.context(r)}
    if Enum.member?(names, :owner), do: GenServer.cast(owner, request)
    if Enum.member?(names, :peer), do: GenServer.cast(peer, request)
    {:reply, names, r}
  end

  def handle_call(:view, _from, r), do: {:reply, T.view(r), r}
  def handle_call(:ping, _from, r), do: {:reply, :pong, r}

  def handle_cast({:transfer_req, from, requester, context}, r) do
    GenServer.cast(from, {:transfer_ack, T.answer(r, requester, context)})
    {:noreply, r}
  end

  def handle_cast({:transfer_ack, payload}, r), do: {:noreply, T.receive_ack(r, payload)}
end

defmodule Fix.TrackerDriver do
  # The finding's sequence with three replica processes. Nothing here says
  # in which order the observer handles the two acks.
  def t1(owner, peer, obs) do
    # 1. the owner tracks "k". The peer hears it, the observer does not.
    :ok = GenServer.call(owner, {:join, "k", %{n: 1}}, :infinity)
    hb = GenServer.call(owner, :heartbeat, :infinity)
    :ok = GenServer.call(peer, {:deliver, hb}, :infinity)

    # 2. the owner replaces the tag of "k". Nobody hears that heartbeat.
    :ok = GenServer.call(owner, {:leave, "k"}, :infinity)
    _lost = GenServer.call(owner, :heartbeat, :infinity)

    # 3. the peer tracks a presence of its own (the owner misses it), the
    #    owner gives "k" its final tag, and the observer hears both.
    :ok = GenServer.call(peer, {:join, "peer-own", %{}}, :infinity)
    :ok = GenServer.call(owner, {:join, "k", %{n: 3}}, :infinity)
    hb_peer = GenServer.call(peer, :heartbeat, :infinity)
    hb_owner = GenServer.call(owner, :heartbeat, :infinity)
    :ok = GenServer.call(obs, {:deliver, hb_owner}, :infinity)
    :ok = GenServer.call(obs, {:deliver, hb_peer}, :infinity)

    # Healthy network from here. The observer asks; owner and peer answer.
    asked = GenServer.call(obs, {:sample, owner, peer}, :infinity)
    # Both have answered once they reply to a ping sent after the request.
    :pong = GenServer.call(owner, :ping, :infinity)
    :pong = GenServer.call(peer, :ping, :infinity)

    {asked, GenServer.call(obs, :view, :infinity), GenServer.call(owner, :view, :infinity)}
  end
end
