# Two shards of the UNMODIFIED Group.Replica (phoenixframework/group,
# 054b6cc), one on each node, where the left one is stopped and started
# again while the right one and both nodes go on, and where one frame is
# not sent (test/step97_group_restart_test.exs). The shards are those of
# test/fixtures/group_run.ex and group_two.ex.
defmodule Fix.GroupRestart do
  alias Group.Replica
  @compile {:no_warn_undefined, [Replica, Fix.GroupTwo, Fix.GroupPrune]}
  @shard :g_replica_0

  # `WireProtocol.new_generation/0` is
  # `{System.unique_integer([:monotonic, :positive]), make_ref()}`: of two
  # generations made in one VM the later has the greater integer. Here
  # the integer is what the shard was started with (1, then 2).
  def new_generation, do: {Process.get(:group_generation, 1), make_ref()}

  # What is replaced when a shard starts a second time: as in step 94
  # (Fix.GroupTwo.stubs/0, Fix.GroupPrune.stubs/0), except that a
  # generation is not always 1 and that a changed generation of the peer
  # is the code's own (`maybe_purge_remote_generation/4`).
  def stubs do
    Fix.GroupTwo.stubs()
    |> Map.merge(Fix.GroupPrune.stubs())
    |> Map.put({Replica.WireProtocol, :new_generation, 0}, {__MODULE__, :new_generation})
    |> Map.delete({Replica, :maybe_purge_remote_generation, 4})
  end

  # What a shard does when it starts and step 94 replaced by nothing (a
  # shard that starts with empty tables has nothing to repair or replay):
  # the code's own, for a shard that starts with the tables of another.
  def start_up do
    [
      {Replica, :replay_local_journal, 1},
      {Replica, :rebuild_registry_projections, 1},
      {Replica, :rebuild_monitors, 1},
      {Replica.Data, :repair_local_replica_journal, 2},
      {Replica.Data, :repair_shard_indexes, 2}
    ]
  end

  ## One frame that is not sent

  # `:erlang.send_nosuspend(dest, msg, [:noconnect])` as in step 94 (sent
  # when the node is connected), and it may answer `false` with nothing
  # sent, as it does when the distribution buffer is busy: as often in
  # the life of a shard as the shard was started with (its budget; 0 for
  # a shard whose sends are never refused). At each send while the budget
  # lasts both are explored (`GlaPlus.Model.choose/1`). `only` says which
  # messages may be refused: `:any`, or `:frame` for the replica frames
  # (heads, delta_batch, needs, applied: what `Group.Transport.DistErl`
  # sends) and not the messages of the discovery.
  def busy_any(dest, msg, opts), do: busy(dest, msg, opts, :any)
  def busy_frame(dest, msg, opts), do: busy(dest, msg, opts, :frame)

  defp busy({_name, node} = dest, msg, opts, only) do
    cond do
      not :lists.member(node, Node.list()) ->
        false

      Process.get(:busy_budget, 0) > 0 and may_refuse?(msg, only) and
          GlaPlus.Model.choose([false, true]) ->
        Process.put(:busy_budget, Process.get(:busy_budget) - 1)
        false

      true ->
        Fix.GroupTwo.send_nosuspend(dest, msg, opts)
    end
  end

  defp may_refuse?(_msg, :any), do: true
  defp may_refuse?({:group_replica_frame, _node, _frame}, :frame), do: true
  defp may_refuse?(_msg, :frame), do: false

  ## clients

  def quiet, do: Process.sleep(1_000)

  # A client: `steps` in order; the answers of the steps that have one.
  # `side` is :left or :right, the node it is on; `left` and `right` are
  # the shards the scenario starts with, `other` the other client.
  #
  #   {:join, key}, {:leave, key}, {:register, key}
  #       the request Group.join/3 (...) sends the shard of this node
  #   {:member, key}, :kill   a process of its own that joins, and its end
  #   :read      what both shards have: {left, right}, each
  #              {members of "room", owner of "k"}
  #   :all       {left, right}, each {members of "room", owner of "k", the
  #              count of "room" (`pg_counts`), whose claims of "k"}
  #   :mine, :theirs   what the shard of this node, of the other node has
  #   :streams   {left, right}, each `Fix.GroupRestartShard.streams/2`
  #   :stop      the shard of this node is killed (and is gone)
  #   :start     a shard of this node is started, with generation 2 (and
  #              the time 1: it is the left node's)
  #   :again     a shard of this node is started with the tables of the
  #              one that was killed (see below)
  #   :quiet, {:sleep, ms}
  #
  # In what is read a process has a name: :l and :r the clients, :m the
  # process of a {:member, key} step.
  def client(side, left, right, other, steps) do
    Process.put(:nodes, {node(left), node(right)})
    Enum.flat_map(steps, &step(&1, side, other))
  end

  defp step({:join, key}, _side, _other),
    do: [request({:join, nil, ask(@shard, :generation), key, self(), %{}})]

  defp step({:leave, key}, _side, _other),
    do: [request({:leave, nil, ask(@shard, :generation), key, self()})]

  defp step({:register, key}, _side, _other),
    do: [request({:register, nil, ask(@shard, :generation), key, self(), %{}})]

  defp step({:unregister, key}, _side, _other),
    do: [request({:unregister, nil, ask(@shard, :generation), key})]

  defp step({:member, key}, _side, _other) do
    client = self()

    pid =
      spawn(fn ->
        answer = request({:join, nil, ask(@shard, :generation), key, self(), %{}})
        send(client, {:joined, answer})
        receive do: (:never -> :ok)
      end)

    Process.put(:member, pid)
    receive do: ({:joined, answer} -> [answer])
  end

  defp step(:kill, _side, _other) do
    Process.exit(Process.get(:member), :kill)
    []
  end

  defp step(:read, side, other) do
    who = who(side, other)
    [{named(ask(shard(side, :left), :read), who), named(ask(shard(side, :right), :read), who)}]
  end

  defp step(:all, side, other) do
    who = who(side, other)
    [{all(ask(shard(side, :left), :all), who), all(ask(shard(side, :right), :all), who)}]
  end

  defp step(:mine, side, other), do: [named(ask(@shard, :read), who(side, other))]

  defp step(:theirs, side, other),
    do: [named(ask(shard(side, other_side(side)), :read), who(side, other))]

  defp step(:streams, side, _other) do
    {lnode, rnode} = Process.get(:nodes)

    [
      {ask(shard(side, :left), {:streams, rnode}), ask(shard(side, :right), {:streams, lnode})}
    ]
  end

  defp step(:their_streams, side, _other) do
    [ask(shard(side, other_side(side)), {:streams, node()})]
  end

  defp step(:stop, _side, _other) do
    pid = Process.whereis(@shard)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    receive do: ({:DOWN, ^ref, :process, ^pid, _reason} -> [])
  end

  defp step(:start, _side, _other) do
    {:ok, _pid} = GenServer.start(Fix.GroupRestartShard, {1, 2, 0})
    []
  end

  # The tables of the shard that was killed are this client's (it is
  # their heir, see Fix.GroupRestartShard.init/1): a shard is started
  # that is given them, and then does `Group.Replica.init/1`.
  defp step(:again, _side, _other) do
    tables = Fix.GroupRestartShard.tables()

    Enum.each(tables, fn table ->
      receive do: ({:"ETS-TRANSFER", ^table, _from, _data} -> :ok)
    end)

    {:ok, pid} = GenServer.start(Fix.GroupRestartShard, {:again, 1, 0})
    Enum.each(tables, &:ets.give_away(&1, pid, nil))
    send(pid, :fix_go)
    # (it has done init/1 when it answers)
    _ = ask(pid, :generation)
    []
  end

  defp step(:quiet, _side, _other) do
    quiet()
    []
  end

  defp step({:sleep, ms}, _side, _other) do
    Process.sleep(ms)
    []
  end

  defp other_side(:left), do: :right
  defp other_side(:right), do: :left

  # how this client addresses the shard of a node: its own by its name,
  # the other node's by name and node
  defp shard(side, side), do: @shard

  defp shard(_side, of) do
    {lnode, rnode} = Process.get(:nodes)
    {@shard, if(of == :left, do: lnode, else: rnode)}
  end

  defp ask(shard, what) do
    send(shard, {:fix_ask, self(), what})
    receive do: ({:fix_answer, ^what, answer} -> answer)
  end

  defp request(request), do: Replica.local_request(@shard, request, :infinity)

  defp who(:left, other), do: {:l, :r, other}
  defp who(:right, other), do: {:r, :l, other}

  defp all({members, owner, count, claims}, who),
    do: {names(members, who), name(owner, who), count, names(claims, who)}

  defp named({members, owner}, who), do: {names(members, who), name(owner, who)}

  defp names(pids, who), do: pids |> Enum.map(&name(&1, who)) |> Enum.sort()

  defp name(nil, _who), do: nil

  defp name(pid, {me, other_name, other}) do
    cond do
      pid == self() -> me
      pid == other -> other_name
      pid == Process.get(:member) -> :m
      true -> :someone
    end
  end
end

# A Fix.GroupShard that is started with `{time, generation, busy}` (what
# `System.system_time/0` is for it, the integer of its generation, and
# how many of its sends may be refused: Fix.GroupRestart.busy_once/3)
# and answers questions about what it has.
defmodule Fix.GroupRestartShard do
  alias Group.Replica
  alias Group.Replica.Data
  alias Group.Replica.WireProtocol
  @compile {:no_warn_undefined, [Replica, Data, WireProtocol, Fix.GroupShard]}

  @tables [
    :g_s0_reg_by_key,
    :g_s0_reg_by_pid,
    :g_s0_reg_claim_by_key,
    :g_s0_reg_claim_by_pid,
    :g_s0_pg_by_key,
    :g_s0_pg_by_pid,
    :g_s0_pg_counts,
    :g_s0_replica_stream_meta,
    :g_s0_replica_oplog,
    :g_s0_replica_oplog_order,
    :g_s0_replica_cursor,
    :g_cluster_nodes,
    :g_node_clusters,
    :g_cluster_leases,
    :g_replication_meta,
    :g_local_cluster_epochs,
    :g_closed_local_cluster_epochs,
    :g_remote_cluster_epochs
  ]

  # the tables `Group.Replica.Data.init/1` makes for one shard
  def tables, do: @tables

  # A shard of an instance that is running: it waits for the tables
  # (Fix.GroupRestart's :again step gives them away to it) and then does
  # `Group.Replica.init/1`, as a shard its supervisor starts again does.
  # `Data.init/1` is not done again: the generation is the old one.
  def init({:again, time, busy}) do
    Process.put(:busy_budget, busy)
    Process.put(:group_time, time)
    {:ok, :waiting}
  end

  def init({time, generation, busy}) do
    Process.put(:group_generation, generation)
    Process.put(:busy_budget, busy)
    Fix.GroupShard.init(time)
  end

  # The same, and the tables have an heir: when this shard ends they are
  # the heir's, as the tables of a real shard that ends are still
  # `Group.Replica.Data`'s. (Fix.GroupShard.init/1 with that between
  # `Data.init/1` and `Replica.init/1`.)
  def init({time, generation, busy, heir}) do
    Process.put(:group_generation, generation)
    Process.put(:busy_budget, busy)
    Process.put(:group_time, time)
    :persistent_term.put({Group, :g}, Fix.GroupShard.config())
    {:ok, _} = Data.init({:g, 1})
    Enum.each(@tables, &:ets.setopts(&1, {:heir, heir, nil}))
    true = Process.register(self(), :g_replica_0)
    Replica.init(name: :g, shard_index: 0, num_shards: 1)
  end

  def handle_info({:"ETS-TRANSFER", _table, _from, _data}, :waiting), do: {:noreply, :waiting}

  def handle_info(:fix_go, :waiting) do
    true = Process.register(self(), :g_replica_0)
    {:ok, state} = Replica.init(name: :g, shard_index: 0, num_shards: 1)
    {:noreply, state}
  end

  def handle_info({:fix_ask, from, what}, state) do
    send(from, {:fix_answer, what, answer(what, state)})
    {:noreply, state}
  end

  def handle_info(message, state), do: Fix.GroupShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}

  defp answer(:read, _state), do: Fix.GroupShard.read()
  defp answer(:generation, _state), do: Data.generation(:g)

  defp answer(:all, _state) do
    {members, owner} = Fix.GroupShard.read()
    claims = Data.registry_claims(:g, 0, nil, "k") |> Enum.map(&elem(&1, 0))
    {members, owner, Data.pg_count(:g, 0, nil, "room"), claims}
  end

  defp answer({:streams, peer}, state), do: streams(peer, state)

  # What the shard has of the sequenced streams, a stream named by the
  # integer of its generation:
  #
  #   {own, cursors, unacknowledged}
  #
  #   own             [{generation, head}]: the streams this shard
  #                   appended to, and how many records each has
  #   cursors         [{generation, cursor}]: the peer's streams this shard
  #                   has applied a prefix of, and its length
  #                   (`replica_cursor`: what it acknowledges)
  #   unacknowledged  [{generation, head}]: the heads this shard still
  #                   advertises to the peer, because the peer has not
  #                   acknowledged them (`pending_replica_heads`)
  def streams(peer, state) do
    own =
      Data.replica_stream_heads(:g, 0)
      |> Enum.map(fn {id, _floor, head} -> {generation(id), head} end)
      |> Enum.sort()

    cursors =
      Data.replica_cursor_streams_for_origin(:g, 0, peer)
      |> Enum.map(fn id -> {generation(id), Data.replica_cursor(:g, 0, id)} end)
      |> Enum.sort()

    pending =
      state.pending_replica_heads
      |> Map.get(peer, %{})
      |> Enum.map(fn {id, {_floor, head, _sent}} -> {generation(id), head} end)
      |> Enum.sort()

    {own, cursors, pending}
  end

  defp generation(stream_id), do: elem(WireProtocol.stream_generation(stream_id), 0)
end

# What every client answered, scenario by scenario
# (test/step97_group_restart_test.exs has the steps): each law is the
# whole of what is read, in every run that ends.
defmodule Fix.GroupRestartProps do
  def answers(view), do: {Map.get(view.result, :lcl), Map.get(view.result, :rcl)}

  # both shards have these members of "room", and nobody is registered
  defp room(members), do: {{members, nil}, {members, nil}}

  # :streams, when the left shard has appended `head` records in the
  # generation `generation`, the right one has applied them all, and the
  # left one still advertises `unacknowledged`
  defp replicated(generation, head, unacknowledged),
    do: {{[{generation, head}], [], unacknowledged}, {[], [{generation, head}], []}}

  ## A new generation

  # The member of the first generation is on both sides. With the left
  # shard gone the right one still lists it. When the second generation
  # has said hello, nobody is listed on either side, though the member
  # is alive; the right shard has no cursor of the first generation. A
  # join in the second generation is on both sides, acknowledged.
  #
  # (Before the restart the left shard may still advertise its head:
  # the right shard acknowledges with the token of the heads it last
  # took, and it took none if the left shard's first heads came before
  # the left shard's hello, as in step 94. Anti-entropy is held.)
  def settled(view),
    do: answers(view) == {settled_as([]), nil} or answers(view) == {settled_as([{1, 1}]), nil}

  defp settled_as(unacknowledged) do
    {:ok,
     [:ok, room([:m]), replicated(1, 1, unacknowledged), {[:m], nil}, room([])] ++
       [:ok, room([:l]), replicated(2, 1, [])]}
  end

  # The right client's member is on both sides after the restart and
  # the left one's member of the first generation on neither (the right
  # shard has no cursor of the left one's: `[]`); then the join of the
  # second generation, with the cursor 1 of generation 2 and nothing
  # unacknowledged. The left shard has the right one's stream (its
  # generation is 1 throughout) up to 1.
  def in_flight(view) do
    answers(view) ==
      {{:ok,
        [:ok, room([:r]), {{[], [{1, 1}], []}, {[{1, 1}], [], []}}] ++
          [:ok, room([:l, :r]), {{[{2, 1}], [{1, 1}], []}, {[{1, 1}], [{2, 1}], []}}]},
       {:ok, [:ok, room([:l, :r])]}}
  end

  # the same up to the first read after the restart
  def in_flight_short(view),
    do: answers(view) == {{:ok, [:ok, room([:r])]}, {:ok, [:ok]}}

  # A member of the old generation, the restart and a join, at once:
  # the join is on both sides and acknowledged, the old member on
  # neither.
  def join_at_once(view),
    do: answers(view) == {{:ok, [:ok, :ok, room([:l]), replicated(2, 1, [])]}, nil}

  ## The same generation

  # The member is on both sides before and after; the stream is the one
  # of generation 1, with one record. A join is its second record. The
  # member of before the restart is killed: gone on both sides (the
  # third record), and everything is acknowledged.
  def again(view) do
    answers(view) ==
      {{:ok,
        [:ok, room([:m]), room([:m]), replicated(1, 1, [])] ++
          [:ok, room([:l, :m]), room([:l]), replicated(1, 3, [])]}, nil}
  end

  ## One frame is not sent

  # :all, when the client is a member, "k" has no owner and no claim
  defp joined, do: {[:l], nil, 1, []}

  # The client registered "k", unregistered it and joined "room": three
  # records. What is read before any anti-entropy turn: the right shard
  # has all three, or it has the first two (the frame with the third was
  # refused) and has acknowledged no more than those; the left shard then
  # still advertises its head.
  defp all_three(unacknowledged),
    do: [{joined(), joined()}, replicated(1, 3, unacknowledged)]

  defp first_two,
    do: [{joined(), {[], nil, 0, []}}, {{[{1, 3}], [], [{1, 3}]}, {[], [{1, 2}], []}}]

  def before_repair(view) do
    answered = [:ok, :ok, :ok]

    answers(view) == {{:ok, answered ++ all_three([])}, nil} or
      answers(view) == {{:ok, answered ++ all_three([{1, 3}])}, nil} or
      answers(view) == {{:ok, answered ++ first_two()}, nil}
  end

  # The same, then what is read after one anti-entropy turn of each
  # shard and after a second one. After the first both sides have the
  # member, once, and "k" has no owner and no claim. The left shard may
  # still advertise its head after the first turn (the frame that was
  # refused is the heads of that turn) and does not after the second.
  def repaired(view) do
    answered = [:ok, :ok, :ok]
    done = [{joined(), joined()}, replicated(1, 3, [])]
    waits = [{joined(), joined()}, replicated(1, 3, [{1, 3}])]

    answers(view) == {{:ok, answered ++ all_three([]) ++ done ++ done}, nil} or
      answers(view) == {{:ok, answered ++ all_three([{1, 3}]) ++ done ++ done}, nil} or
      answers(view) == {{:ok, answered ++ all_three([{1, 3}]) ++ waits ++ done}, nil} or
      answers(view) == {{:ok, answered ++ first_two() ++ done ++ done}, nil}
  end
end
