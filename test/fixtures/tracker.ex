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
    %{name: name, st: st, deltas: [], pending: [], seen: []}
  end

  # `seen` is what an application that only folds the diffs handed to
  # `handle_diff/2` believes is present (as Phoenix.Presence clients do):
  # {key, meta} pairs, joins added and leaves removed. The shard reports a
  # diff for every local change and for every merge.
  def join(r, pid, key, meta) do
    %{
      r
      | st: State.join(r.st, pid, @topic, key, meta),
        seen: notify(r.seen, [{key, meta}], [])
    }
  end

  # The tables are mutable: look up what is held BEFORE changing the state.
  def leave(r, pid, key) do
    left = held(r, pid, key)
    %{r | st: State.leave(r.st, pid, @topic, key), seen: notify(r.seen, [], left)}
  end

  # Tracker.update/5: Shard.put_update/6 replaces the presence in one step.
  def update(r, pid, key, meta) do
    left = held(r, pid, key)

    %{
      r
      | st: State.leave_join(r.st, pid, @topic, key, meta),
        seen: notify(r.seen, [{key, meta}], left)
    }
  end

  defp held(r, pid, key) do
    case State.get_by_pid(r.st, pid, @topic, key) do
      nil -> []
      {_value_key, meta, _tag} -> [{key, meta}]
    end
  end

  defp notify(seen, joins, leaves), do: Enum.sort((seen ++ joins) -- leaves)

  defp pairs(values),
    do: Enum.map(values, fn {{_topic, _pid, key}, meta, _tag} -> {key, meta} end)

  # How the owner replaces the tag of a presence it tracks, and how it gives
  # it its final tag: `untrack` then `track`, or `Tracker.update` twice.
  def retag(r, pid, key, :retrack, :first), do: leave(r, pid, key)
  def retag(r, pid, key, :retrack, :final), do: join(r, pid, key, %{n: 3})
  def retag(r, pid, key, :update, :first), do: update(r, pid, key, %{n: 2})
  def retag(r, pid, key, :update, :final), do: update(r, pid, key, %{n: 3})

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
    {st, joined, left} = State.merge(r.st, delta)

    %{
      r
      | st: st,
        seen: notify(r.seen, pairs(joined), pairs(left)),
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
    {st, joined, left} = State.merge(r.st, payload)

    %{
      r
      | st: st,
        seen: notify(r.seen, pairs(joined), pairs(left)),
        deltas: push(r.deltas, r.st, payload)
    }
  end

  # Shard.push_delta_generation/2: a transfer of the full state drops the
  # delta history.
  defp push(_deltas, _parent, {%State{mode: :normal}, _}), do: []

  defp push(deltas, parent, %State{mode: :delta} = delta),
    do: DeltaGeneration.push(parent, deltas, delta, @sizes)

  def context(r), do: elem(State.clocks(r.st), 1)

  # keys of the presences this replica lists, in table order
  def view(r) do
    r.st |> State.online_list() |> Enum.map(fn {{_topic, _pid, key}, _meta, _tag} -> key end)
  end

  # {what the diffs add up to, what the replica lists,
  #  rows in the pid index, rows in the value table}
  def audit(r) do
    listed = r.st |> State.online_list() |> pairs() |> Enum.sort()
    {r.seen, listed, length(:ets.tab2list(r.st.pids)), length(:ets.tab2list(r.st.values))}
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

  def t1(order), do: t1(order, :retrack)

  def t1(order, variant) do
    pid = self()
    owner = T.new(:owner, :gla_trk_owner, [:peer, :obs])
    peer = T.new(:peer, :gla_trk_peer, [:owner, :obs])
    obs = T.new(:obs, :gla_trk_obs, [:owner, :peer])

    # 1. the owner tracks "k". The peer hears it, the observer does not.
    owner = T.join(owner, pid, "k", %{n: 1})
    {owner, hb} = T.heartbeat(owner)
    peer = T.receive_hb(peer, hb)

    # 2. the owner replaces the tag of "k" (untrack). Nobody hears it.
    owner = T.retag(owner, pid, "k", variant, :first)
    {owner, _lost} = T.heartbeat(owner)

    # 3. the peer tracks a presence of its own (the owner misses it), the
    #    owner gives "k" its final tag, and the observer hears both.
    peer = T.join(peer, pid, "peer-own", %{})
    owner = T.retag(owner, pid, "k", variant, :final)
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

  def handle_call({:retag, key, variant, which}, {pid, _tag}, r),
    do: {:reply, :ok, T.retag(r, pid, key, variant, which)}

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

  # The same for any replica: `owner`, `peer`, `obs` are the three pids.
  def handle_call({:sample, owner, peer, obs}, _from, r) do
    {r, names} = T.asks(r)
    request = {:transfer_req, self(), r.name, T.context(r)}
    if Enum.member?(names, :owner), do: GenServer.cast(owner, request)
    if Enum.member?(names, :peer), do: GenServer.cast(peer, request)
    if Enum.member?(names, :obs), do: GenServer.cast(obs, request)
    {:reply, names, r}
  end

  def handle_call(:context, _from, r), do: {:reply, T.context(r), r}
  def handle_call(:view, _from, r), do: {:reply, T.view(r), r}
  def handle_call(:audit, _from, r), do: {:reply, T.audit(r), r}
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
  def t1(owner, peer, obs), do: t1(owner, peer, obs, :retrack)

  def t1(owner, peer, obs, variant) do
    # 1. the owner tracks "k". The peer hears it, the observer does not.
    :ok = GenServer.call(owner, {:join, "k", %{n: 1}}, :infinity)
    hb = GenServer.call(owner, :heartbeat, :infinity)
    :ok = GenServer.call(peer, {:deliver, hb}, :infinity)

    # 2. the owner replaces the tag of "k". Nobody hears that heartbeat.
    :ok = GenServer.call(owner, {:retag, "k", variant, :first}, :infinity)
    _lost = GenServer.call(owner, :heartbeat, :infinity)

    # 3. the peer tracks a presence of its own (the owner misses it), the
    #    owner gives "k" its final tag, and the observer hears both.
    :ok = GenServer.call(peer, {:join, "peer-own", %{}}, :infinity)
    :ok = GenServer.call(owner, {:retag, "k", variant, :final}, :infinity)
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

# The same four presence operations, but WHICH heartbeats are lost is left to
# the model checker: each of the four heartbeats of the lossy phase reaches
# a chosen subset of the other two replicas. Then the network is healthy for
# two full rounds (every heartbeat delivered, every replica samples).
defmodule Fix.TrackerLossyDriver do
  def run(owner, peer, obs), do: run(owner, peer, obs, :retrack, :in_turn)
  def run(owner, peer, obs, variant), do: run(owner, peer, obs, variant, :in_turn)

  # sampling: :in_turn, each replica's transfers finish before the next one
  # samples; :together, all three sample at once and their transfers race.
  def run(owner, peer, obs, variant, sampling) do
    :ok = GenServer.call(owner, {:join, "k", %{n: 1}}, :infinity)
    spread(owner, peer, obs)
    :ok = GenServer.call(owner, {:retag, "k", variant, :first}, :infinity)
    spread(owner, peer, obs)
    :ok = GenServer.call(peer, {:join, "peer-own", %{}}, :infinity)
    :ok = GenServer.call(owner, {:retag, "k", variant, :final}, :infinity)
    spread(peer, owner, obs)
    spread(owner, peer, obs)

    heal(owner, peer, obs, sampling)
    heal(owner, peer, obs, sampling)

    {{view(obs), view(peer), view(owner)}, {context(obs), context(peer), context(owner)},
     {audit(obs), audit(peer), audit(owner)}}
  end

  # A heartbeat from `from` that reaches none, one or both of the others.
  defp spread(from, first, second) do
    hb = GenServer.call(from, :heartbeat, :infinity)

    case GlaPlus.Model.choose([:none, :first, :second, :both]) do
      :none ->
        :ok

      :first ->
        :ok = GenServer.call(first, {:deliver, hb}, :infinity)

      :second ->
        :ok = GenServer.call(second, {:deliver, hb}, :infinity)

      :both ->
        :ok = GenServer.call(first, {:deliver, hb}, :infinity)
        :ok = GenServer.call(second, {:deliver, hb}, :infinity)
    end
  end

  # One healthy round: everybody's heartbeat reaches everybody, then each
  # replica ends a sampling window. Transfer requests and acks are casts
  # between the replicas; the pings make sure the answers have been sent
  # before the next replica samples.
  defp heal(owner, peer, obs, sampling) do
    hb = GenServer.call(owner, :heartbeat, :infinity)
    :ok = GenServer.call(peer, {:deliver, hb}, :infinity)
    :ok = GenServer.call(obs, {:deliver, hb}, :infinity)
    hb = GenServer.call(peer, :heartbeat, :infinity)
    :ok = GenServer.call(owner, {:deliver, hb}, :infinity)
    :ok = GenServer.call(obs, {:deliver, hb}, :infinity)
    hb = GenServer.call(obs, :heartbeat, :infinity)
    :ok = GenServer.call(owner, {:deliver, hb}, :infinity)
    :ok = GenServer.call(peer, {:deliver, hb}, :infinity)

    case sampling do
      :in_turn ->
        sample(obs, owner, peer, obs)
        sample(peer, owner, peer, obs)
        sample(owner, owner, peer, obs)

      :together ->
        _asked = GenServer.call(obs, {:sample, owner, peer, obs}, :infinity)
        _asked = GenServer.call(peer, {:sample, owner, peer, obs}, :infinity)
        _asked = GenServer.call(owner, {:sample, owner, peer, obs}, :infinity)
        # every request has been answered once each replica replied to a
        # ping sent after all of them; the acks are then queued ahead of
        # anything the driver sends next
        :pong = GenServer.call(owner, :ping, :infinity)
        :pong = GenServer.call(peer, :ping, :infinity)
        :pong = GenServer.call(obs, :ping, :infinity)
    end
  end

  defp sample(who, owner, peer, obs) do
    _asked = GenServer.call(who, {:sample, owner, peer, obs}, :infinity)
    :pong = GenServer.call(owner, :ping, :infinity)
    :pong = GenServer.call(peer, :ping, :infinity)
    :pong = GenServer.call(obs, :ping, :infinity)
  end

  defp view(replica), do: GenServer.call(replica, :view, :infinity)
  defp context(replica), do: GenServer.call(replica, :context, :infinity)
  defp audit(replica), do: GenServer.call(replica, :audit, :infinity)
end

# Fix.TrackerLossyDriver without processes: the same steps applied to three
# replica states in one process, with the heartbeat choices and the order
# of each sample's acks given as arguments. Runs on the BEAM only; it is
# how a schedule the model checker found is replayed against the real code.
defmodule Fix.TrackerLossyReplay do
  alias Fix.Tracker, as: T

  # choices: one of :none | :first | :second | :both per lossy heartbeat
  # orders: :forward | :reverse per sample (six samples), relative to the
  #         order in which the sampler listed whom it asks
  def run(choices, orders), do: run(choices, orders, :retrack)

  def run([c1, c2, c3, c4], orders, variant) do
    pid = self()

    w = %{
      owner: T.new(:owner, :gla_trk_owner, [:peer, :obs]),
      peer: T.new(:peer, :gla_trk_peer, [:owner, :obs]),
      obs: T.new(:obs, :gla_trk_obs, [:owner, :peer])
    }

    w = Map.update!(w, :owner, &T.join(&1, pid, "k", %{n: 1}))
    w = spread(w, :owner, :peer, :obs, c1)
    w = Map.update!(w, :owner, &T.retag(&1, pid, "k", variant, :first))
    w = spread(w, :owner, :peer, :obs, c2)
    w = Map.update!(w, :peer, &T.join(&1, pid, "peer-own", %{}))
    w = Map.update!(w, :owner, &T.retag(&1, pid, "k", variant, :final))
    w = spread(w, :peer, :owner, :obs, c3)
    w = spread(w, :owner, :peer, :obs, c4)

    {w, asked1} = heal(w, Enum.take(orders, 3))
    {w, asked2} = heal(w, Enum.drop(orders, 3))

    %{
      views: {T.view(w.obs), T.view(w.peer), T.view(w.owner)},
      clocks: {T.context(w.obs), T.context(w.peer), T.context(w.owner)},
      audit: {T.audit(w.obs), T.audit(w.peer), T.audit(w.owner)},
      asked: asked1 ++ asked2
    }
  end

  defp spread(w, from, first, second, choice) do
    {r, hb} = T.heartbeat(w[from])
    w = Map.put(w, from, r)

    case choice do
      :none -> w
      :first -> deliver(w, first, hb)
      :second -> deliver(w, second, hb)
      :both -> w |> deliver(first, hb) |> deliver(second, hb)
    end
  end

  defp deliver(w, to, hb), do: Map.update!(w, to, &T.receive_hb(&1, hb))

  defp heal(w, [o1, o2, o3]) do
    w = spread(w, :owner, :peer, :obs, :both)
    w = spread(w, :peer, :owner, :obs, :both)
    w = spread(w, :obs, :owner, :peer, :both)
    {w, a1} = sample(w, :obs, o1)
    {w, a2} = sample(w, :peer, o2)
    {w, a3} = sample(w, :owner, o3)
    {w, [obs: a1, peer: a2, owner: a3]}
  end

  defp sample(w, who, order) do
    {r, names} = T.asks(w[who])
    w = Map.put(w, who, r)
    context = T.context(r)
    acks = for name <- names, do: T.answer(w[name], who, context)
    acks = if order == :reverse, do: Enum.reverse(acks), else: acks
    {Map.put(w, who, Enum.reduce(acks, w[who], &T.receive_ack(&2, &1))), names}
  end
end
