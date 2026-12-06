# Two shards of the UNMODIFIED Group.Replica (phoenixframework/group,
# 054b6cc), one on each node, for the sequence of
# https://github.com/phoenixframework/group/issues/32: both nodes connect
# a named cluster, and the shard of the left node is killed while it
# takes the right node's `replica_cluster_open`
# (test/step104_group_published_issues_test.exs). The shards are those
# of test/fixtures/group_restart.ex, started with an heir of the tables.
defmodule Fix.GroupIssue32 do
  alias Group.Replica
  @compile {:no_warn_undefined, [Replica, Fix.GroupStub, Fix.GroupRestart, Fix.GroupIssueShard]}
  @shard :g_replica_0

  # A request to `Group.Replica.Data` is a `GenServer.call/3` of the
  # shard: Data does it, and the shard waits for the answer. A shard that
  # is killed while it waits has had the request done (or not yet: that
  # is the same as being killed after the request before). Here the shard
  # does the request itself (Fix.GroupStub.data_call/3), and the answer is
  # a step of its own, so that the shard can be killed between two
  # requests. Without it both requests and everything up to the shard's
  # next send or receive are one step, and no kill comes between them.
  # (Only for a shard that can be killed, Fix.GroupIssueShard.init/1: for
  # the others the step would be states and nothing else.)
  def data_call_then_a_step(server, request, timeout) do
    reply = Fix.GroupStub.data_call(server, request, timeout)
    if Process.get(:fix_can_be_killed, false), do: :answered = GlaPlus.Model.choose([:answered])
    reply
  end

  # What is replaced: step 97's (Fix.GroupRestart.stubs/0), except what a
  # named cluster needs of the code itself. `data_call`: `:a_step` (a
  # request to Data and then a step) or `:inline` (step 97's: no step).
  def stubs(data_call \\ :a_step) do
    Fix.GroupRestart.stubs()
    |> Map.drop(named_clusters())
    |> Map.put(
      {GenServer, :call, 3},
      case data_call do
        :a_step -> {__MODULE__, :data_call_then_a_step}
        :inline -> {Fix.GroupStub, :data_call}
      end
    )
  end

  # the code's own here, where Fix.GroupPrune has a stub that raises
  def named_clusters do
    [
      {Replica, :accepted_replica_cluster_epochs, 4},
      {Replica, :do_cluster_connect, 4},
      {Replica, :purge_superseded_remote_streams, 3}
    ]
  end

  ## clients

  # A client: `steps` in order; the answers of the steps that have one.
  # `side` is :left or :right, the node it is on; `left` and `right` are
  # the shards the scenario starts with.
  #
  #   {:connect, cluster}   `Group.connect/2`: Data activates the cluster
  #       (asked of the shard, which does Data's requests here) and the
  #       barrier request to the shard, as `Group.connect_clusters/3` has
  #       them; `Data.await_closed_local_clusters/3` before them is left
  #       out (no cluster is closed in these scenarios)
  #   {:join, cluster, key} the request `Group.join/4` sends the shard
  #   :read      what both shards have of the cluster "blue": {left,
  #              right}, each {members of "room", the nodes it routes
  #              "blue" to (`Data.cluster_nodes/2`), as :left and :right}
  #   :watch     monitors the shard of this node
  #   :restart   waits until the shard that is watched has ended, starts
  #              one and gives it the tables (step 97's :again: what the
  #              supervisor of the shards does)
  #   :now       tells the killer (below) that it may kill
  #   :quiet, {:sleep, ms}
  def client(side, left, right, steps, killer) do
    Process.put(:nodes, {node(left), node(right)})
    Process.put(:killer, killer)
    Enum.flat_map(steps, &step(&1, side))
  end

  defp step(:now, _side) do
    send(Process.get(:killer), :now)
    []
  end

  defp step({:connect, cluster}, _side) do
    :ok = ask(@shard, {:connect, [cluster]})
    [request(:cluster_connect_barrier)]
  end

  defp step({:join, cluster, key}, _side),
    do: [request({:join, cluster, ask(@shard, {:epoch, cluster}), key, self(), %{}})]

  defp step(:read, side) do
    {lnode, _rnode} = Process.get(:nodes)

    [
      {named(ask(shard(side, :left), :blue), lnode),
       named(ask(shard(side, :right), :blue), lnode)}
    ]
  end

  defp step(:watch, _side) do
    Process.put(:watched, Process.monitor(Process.whereis(@shard)))
    []
  end

  defp step(:restart, _side) do
    ref = Process.get(:watched)
    receive do: ({:DOWN, ^ref, :process, _pid, _reason} -> :ok)
    tables = Fix.GroupRestartShard.tables()

    Enum.each(tables, fn table ->
      receive do: ({:"ETS-TRANSFER", ^table, _from, _data} -> :ok)
    end)

    {:ok, pid} = GenServer.start(Fix.GroupIssueShard, {:again, 1, 0})
    Enum.each(tables, &:ets.give_away(&1, pid, nil))
    send(pid, :fix_go)
    # (it has done init/1 when it answers)
    _ = ask(pid, :generation)
    []
  end

  defp step(:quiet, _side) do
    Process.sleep(1_000)
    []
  end

  defp step({:sleep, ms}, _side) do
    Process.sleep(ms)
    []
  end

  # Kills the shard of its node, once: `ms` after the start, at any
  # moment among the steps the other processes take at that time; or
  # (`:told`) at any moment after a client's :now.
  def killer(:told) do
    receive do: (:now -> :ok)
    Process.exit(Process.whereis(@shard), :kill)
    :killed
  end

  def killer(ms) do
    Process.sleep(ms)
    Process.exit(Process.whereis(@shard), :kill)
    :killed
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

  defp named({members, routes}, lnode) do
    {Enum.map(members, &if(&1 == self(), do: :me, else: :someone)),
     routes |> Enum.map(&if(&1 == lnode, do: :left, else: :right)) |> Enum.sort()}
  end
end

# A Fix.GroupRestartShard that also does what `Group.connect/2` asks of
# `Group.Replica.Data` and answers questions about a named cluster.
defmodule Fix.GroupIssueShard do
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Data, Fix.GroupRestartShard]}

  # (a shard whose tables have an heir is the one a scenario kills)
  def init({_time, _generation, _busy, _heir} = arg) do
    Process.put(:fix_can_be_killed, true)
    Fix.GroupRestartShard.init(arg)
  end

  def init(arg), do: Fix.GroupRestartShard.init(arg)

  # `Data.activate_local_clusters_durable/2`: the epoch, the routes, and
  # the `{:cluster_connect, ...}` request to shard 0 (this process), which
  # the shard takes as its next local request
  def handle_info({:fix_ask, from, {:connect, clusters} = what}, state) when is_map(state) do
    _epochs = Data.activate_local_clusters_durable(:g, clusters)
    send(from, {:fix_answer, what, :ok})
    {:noreply, state}
  end

  def handle_info({:fix_ask, from, {:epoch, cluster} = what}, state) when is_map(state) do
    send(from, {:fix_answer, what, Data.local_cluster_epoch(:g, cluster)})
    {:noreply, state}
  end

  def handle_info({:fix_ask, from, :blue}, state) when is_map(state) do
    members = Data.pg_members(:g, 0, "blue", "room") |> Enum.map(&elem(&1, 0)) |> Enum.sort()
    send(from, {:fix_answer, :blue, {members, Data.cluster_nodes(:g, "blue")}})
    {:noreply, state}
  end

  def handle_info(message, state), do: Fix.GroupRestartShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}
end

# What the clients answered (test/step104_group_published_issues_test.exs
# has the steps): each law is the whole of what is read, in every run
# that ends.
defmodule Fix.GroupIssue32Props do
  def answers(view), do: {Map.get(view.result, :lcl), Map.get(view.result, :rcl)}

  # Both nodes have connected "blue"; the left client has then joined
  # "room" in it. Both shards have the member, and each routes "blue" to
  # both nodes.
  def read_on_the_peer(view) do
    both = {[:me], [:left, :right]}
    answers(view) == {{:ok, [:ok, :ok, {both, both}]}, {:ok, [:ok]}}
  end

  # What the issue says: the left shard has the member and routes "blue"
  # to its own node only; the right shard routes "blue" to both nodes
  # and does not have the member.
  def stranded(view) do
    answers(view) ==
      {{:ok, [:ok, :ok, {{[:me], [:left]}, {[], [:left, :right]}}]}, {:ok, [:ok]}}
  end

  def read_on_the_peer_or_stranded(view), do: read_on_the_peer(view) or stranded(view)
end
