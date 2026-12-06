# Two shards of the UNMODIFIED Group.Replica (phoenixframework/group,
# 054b6cc), one on each node, for the sequence of
# https://github.com/phoenixframework/group/issues/33: the left shard's
# lease of the right node ends between the two halves of a
# `Group.connect/2` on the left node
# (test/step104_group_published_issues_test.exs). The left node is the
# issue's b, the right one its c.
defmodule Fix.GroupIssue33 do
  alias Group.Replica
  @compile {:no_warn_undefined, [Replica, Fix.GroupIssue32]}
  @shard :g_replica_0

  # `System.monotonic_time/1`: what the shard was told (0 at first). A
  # lease ends when a shard is told a time later than the lease allows
  # and has heard nothing since: no heartbeat arrived in between.
  def monotonic_time(_unit), do: Process.get(:group_mono, 0)

  # What is replaced: as for issue 32 (a request to Data is not a step
  # of its own here: no shard is killed), except the clock and the end
  # of a lease, which are the code's own.
  def stubs do
    Fix.GroupIssue32.stubs(:inline)
    |> Map.drop([
      {Replica, :expire_stale_replica_peers, 1},
      {Replica, :expire_replica_peer, 2}
    ])
    |> Map.put({System, :monotonic_time, 1}, {__MODULE__, :monotonic_time})
  end

  # A client: `steps` in order; the answers of the steps that have one.
  #
  #   {:join, key}   the request `Group.join/3` sends the shard (the
  #                  default cluster)
  #   :connect       `Group.connect(:g, "blue")`, as in Fix.GroupIssue32
  #   :connect_then_turn   the same, with the shard's anti-entropy turn
  #                  between Data's half and the shard's
  #                  (Fix.GroupIssue33Shard)
  #   :lane          the shard of this node is given the row of a second
  #                  lane of the other node (Fix.GroupIssue33Shard)
  #   {:clock, ms}   the shard of this node is told the time
  #   :read          what both shards have of "room": {left, right}, each
  #                  the members, :me for this client
  #   :discovery     what the left shard has of its discovery of the right
  #                  node: {probe epoch, is a probe pending, has it the
  #                  right shard}
  #   {:sleep, ms}
  def client(side, left, right, steps) do
    Process.put(:nodes, {node(left), node(right)})
    Enum.flat_map(steps, &step(&1, side))
  end

  defp step({:join, key}, _side),
    do: [request({:join, nil, ask(@shard, :generation), key, self(), %{}})]

  defp step(:connect, _side) do
    :ok = ask(@shard, {:connect, ["blue"]})
    [request(:cluster_connect_barrier)]
  end

  defp step(:connect_then_turn, _side) do
    :ok = ask(@shard, :connect_then_turn)
    [request(:cluster_connect_barrier)]
  end

  defp step(:lane, side) do
    :ok = ask(@shard, {:lane, other_node(side)})
    []
  end

  defp step({:clock, ms}, _side) do
    :ok = ask(@shard, {:clock, ms})
    []
  end

  defp step(:read, side),
    do: [{named(ask(shard(side, :left), :read)), named(ask(shard(side, :right), :read))}]

  defp step(:discovery, side) do
    {_lnode, rnode} = Process.get(:nodes)
    [ask(shard(side, :left), {:discovery, rnode})]
  end

  defp step({:sleep, ms}, _side) do
    Process.sleep(ms)
    []
  end

  defp other_node(side) do
    {lnode, rnode} = Process.get(:nodes)
    if side == :left, do: rnode, else: lnode
  end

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

  defp named({members, _owner}),
    do: Enum.map(members, &if(&1 == self(), do: :me, else: :someone))
end

# A Fix.GroupIssueShard that is started with `{time, interval}` (what
# `System.system_time/0` is for it, and the interval of its anti-entropy
# timer) and can be told the time and given the row of a second lane.
defmodule Fix.GroupIssue33Shard do
  alias Group.Replica
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Replica, Data, Fix.GroupShard, Fix.GroupIssueShard]}

  def init({time, interval}) do
    Process.put(:group_generation, 1)
    Process.put(:busy_budget, 0)
    Process.put(:group_time, time)

    :persistent_term.put(
      {Group, :g},
      %{Fix.GroupShard.config() | replicated_anti_entropy_interval: interval}
    )

    {:ok, _} = Data.init({:g, 1})
    true = Process.register(self(), :g_replica_0)
    Replica.init(name: :g, shard_index: 0, num_shards: 1)
  end

  def handle_info({:fix_ask, from, {:clock, ms} = what}, state) do
    Process.put(:group_mono, ms)
    send(from, {:fix_answer, what, :ok})
    {:noreply, state}
  end

  # A node of the scenarios has one shard. With one shard the lane whose
  # lease ends is the node's last, and `Data.expire_remote_replica_lane/3`
  # retires the node: its authority and its routes are deleted. With two
  # shards the other lane's row is still there and the node stays. This
  # puts that row there, with what shard 0 has for its own lane: it
  # stands for a shard 1 whose lease of the node has not ended. Nothing
  # else of a second shard is in the scenario.
  def handle_info({:fix_ask, from, {:lane, node} = what}, state) do
    [{{:remote_view_info, 0, ^node}, generation, exact, observed}] =
      :ets.lookup(:g_replication_meta, {:remote_view_info, 0, node})

    true =
      :ets.insert(
        :g_replication_meta,
        {{:remote_view_info, 1, node}, generation, exact, observed}
      )

    send(from, {:fix_answer, what, :ok})
    {:noreply, state}
  end

  # The issue's steps 4 to 6 in the order it has them: Data activates
  # "blue" (the revision is one more, and the `cluster_connect` request
  # is in this shard's mailbox), and the shard takes its anti-entropy
  # turn before that request. On a node that is so when the timer's
  # message is in the mailbox before Data's; here Data's requests are
  # done by the shard, so the turn is called from this clause.
  def handle_info({:fix_ask, from, :connect_then_turn = what}, state) do
    _epochs = Data.activate_local_clusters_durable(:g, ["blue"])
    send(from, {:fix_answer, what, :ok})
    Replica.handle_info({:group_replica_anti_entropy, state.anti_entropy_ref}, state)
  end

  def handle_info({:fix_ask, from, {:discovery, node} = what}, state) do
    answer =
      {Map.get(state.peer_probe_epochs, node, 0), Map.has_key?(state.pending_peer_probes, node),
       Map.has_key?(state.remote_shards, node)}

    send(from, {:fix_answer, what, answer})
    {:noreply, state}
  end

  def handle_info(message, state), do: Fix.GroupIssueShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}
end

# What the clients answered: each law is the whole of what is read, in
# every run that ends.
defmodule Fix.GroupIssue33Props do
  def answers(view), do: {Map.get(view.result, :lcl), Map.get(view.result, :rcl)}

  # The right client has joined "room"; at the end both shards have it,
  # and the left shard's discovery of the right node is over (one lease
  # has ended: the probe epoch is 1).
  def head_recovered(view) do
    {left, right} = answers(view)

    right == {:ok, [:ok, {[:me], [:me]}]} and
      left in [{:ok, [:ok, {1, false, true}]}, {:ok, [:ok, {0, false, true}]}]
  end
end
