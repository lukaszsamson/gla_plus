# Group.Replica.Data (phoenixframework/group, 054b6cc, unmodified) as a
# process of its own, as it is on a node: it owns every table, the
# shards read the tables and ask it with `GenServer.call/3` for what it
# serialises (test/step109_group_data_process_test.exs). Until here a
# shard did Data's requests itself (Fix.GroupStub.data_call/3) and owned
# the tables.
defmodule Fix.GroupDataServer do
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Data, Fix.GroupShard]}

  # names the library makes at run time
  def atoms, do: [:g_data, :g_replica_0, :g_replica_1]

  # `{time, shards}`: what `System.system_time/0` is for this process,
  # and the number of shards of the instance (`{time, shards, delay}`:
  # it starts after `delay` ms). Group's supervisor puts
  # the configuration and starts Data with the name `:g_data`
  # (`Data.start_link/1`) before any shard.
  def init({time, shards, delay}) do
    Process.sleep(delay)
    init({time, shards})
  end

  def init({time, shards}) do
    Process.put(:group_time, time)
    :persistent_term.put({Group, :g}, %{Fix.GroupShard.config() | num_shards: shards})
    true = Process.register(self(), :g_data)
    Data.init({:g, shards})
  end

  # (a server answers when its init/1 is done: a shard of the scenario
  # asks this first, where a supervisor starts the shards after Data)
  def handle_call(:fix_ready, _from, state), do: {:reply, :ok, state}
  def handle_call(request, from, state), do: Data.handle_call(request, from, state)
  def handle_info(_message, state), do: {:noreply, state}
  def handle_cast(_request, state), do: {:noreply, state}
end

# One shard of the instance: `Group.Replica.init/1` and Group.Replica's
# callbacks, and the questions of the fixtures before this one
# (Fix.GroupShard, Fix.GroupTwoShard). `{time, data}`: what
# `System.system_time/0` is for it, and the Data process of its node.
# `{time, data, index, shards, interval, delay}`: shard `index` of
# `shards`, with that interval of its anti-entropy timer
# (Fix.GroupDataProc.config/1), started after `delay` ms: a supervisor
# starts its children one after the other, and so do the scenarios with
# two shards a node.
defmodule Fix.GroupProcShard do
  alias Group.Replica
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Replica, Data, Fix.GroupShard]}

  def init({time, data}), do: start(time, data, 0, 1)

  def init({time, data, index, shards, interval, delay}) do
    Process.sleep(delay)
    Process.put(:fix_shards, shards)
    Process.put(:fix_interval, interval)
    start(time, data, index, shards)
  end

  defp start(time, data, index, shards) do
    Process.put(:group_time, time)
    :ok = GenServer.call(data, :fix_ready)
    true = Process.register(self(), name(index))
    Replica.init(name: :g, shard_index: index, num_shards: shards)
  end

  # `Replica.shard_name(:g, index)`
  def name(0), do: :g_replica_0
  def name(1), do: :g_replica_1

  def handle_info({:fix_claims, from}, state) do
    pids = Data.registry_claims(:g, 0, nil, "k") |> Enum.map(&elem(&1, 0)) |> Enum.sort()
    send(from, {:fix_claims, self(), pids})
    {:noreply, state}
  end

  # the shard is told the time (`System.monotonic_time/1`, see
  # Fix.GroupIssue33.monotonic_time/1)
  def handle_info({:fix_ask, from, {:clock, ms} = what}, state) do
    Process.put(:group_mono, ms)
    send(from, {:fix_answer, what, :ok})
    {:noreply, state}
  end

  # The shard takes no message for `ms`: what `:sys.suspend/1` and
  # `:sys.resume/1` do to shard 0 on the real nodes of step 104. What
  # arrives meanwhile waits in the order it came in.
  def handle_info({:fix_ask, from, {:hold, ms} = what}, state) do
    send(from, {:fix_answer, what, :ok})
    Process.sleep(ms)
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

  # what the node has of the named cluster "blue": the members of "room"
  # and the nodes it routes the cluster to
  defp answer(:blue, _state) do
    members = Data.pg_members(:g, 0, "blue", "room") |> Enum.map(&elem(&1, 0)) |> Enum.sort()
    {members, Data.cluster_nodes(:g, "blue")}
  end

  # what this shard has of its discovery of `node`:
  # {probe epoch, is a probe pending, has it the peer's shard}
  defp answer({:discovery, node}, state) do
    {Map.get(state.peer_probe_epochs, node, 0), Map.has_key?(state.pending_peer_probes, node),
     Map.has_key?(state.remote_shards, node)}
  end
end

defmodule Fix.GroupDataProc do
  alias Group.Replica
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Replica, Data, Fix.GroupShard, Fix.GroupProcShard]}
  @shard :g_replica_0

  # What is replaced: `stubs` (a set of the steps before) without the
  # request to Data done by the caller. `GenServer.call/3` is the
  # model's own.
  def stubs(stubs), do: Map.delete(stubs, {GenServer, :call, 3})

  # `Group.get_config/1` (a persistent term of the node) for a node
  # with two shards: the number of shards, and the interval of the
  # anti-entropy timer that the shard which asks was started with, so
  # that one shard of a node can have turns and the other none.
  def config(:g) do
    %{
      Fix.GroupShard.config()
      | num_shards: Process.get(:fix_shards, 1),
        replicated_anti_entropy_interval: Process.get(:fix_interval, 1_000)
    }
  end

  def two_shards(stubs), do: Map.put(stubs, {Group, :get_config, 1}, {__MODULE__, :config})

  ## clients

  # A client: `steps` in order; the answers of the steps that have one.
  # `side` is :left or :right, the node it is on; `left` and `right` are
  # the shards 0 the scenario starts with; `killer` a process that is
  # told :now, or nil.
  #
  #   {:connect, cluster}   `Group.connect_clusters/3`: Data activates
  #       the cluster (this process asks Data, which sends shard 0 the
  #       `cluster_connect` request), then the barrier request to shard
  #       0. `Data.await_closed_local_clusters/3` before them is left
  #       out (no cluster is closed in these scenarios).
  #   {:join, cluster, key} `Group.join/4`: the epoch of the cluster is
  #       read from Data's table, and the request is sent to shard 0
  #   {:join, key}          the same in the default cluster
  #   :read      what both nodes have of the cluster "blue": {left,
  #              right}, each {members of "room", the nodes it routes
  #              "blue" to, as :left and :right}
  #   :room      what both nodes have of "room" in the default cluster
  #   :discovery what the left shard 0 has of its discovery of the right
  #              node (Fix.GroupProcShard)
  #   {:clock, ms}, {:hold, ms}   shard 0 of this node is told the time;
  #              takes no message for `ms`
  #   {:hold_b, ms}   shard 1 of this node takes no message for `ms`
  #   :watch     monitors shard 0 of this node
  #   :restart   waits until the shard that is watched has ended and
  #              starts one, as the supervisor of the shards does. The
  #              tables are Data's and stay.
  #   :now       tells the killer that it may kill
  #   :quiet, {:sleep, ms}
  def client(side, left, right, steps, killer) do
    Process.put(:nodes, {node(left), node(right)})
    Process.put(:killer, killer)
    Enum.flat_map(steps, &step(&1, side))
  end

  defp step({:connect, cluster}, _side) do
    _epochs = Data.activate_local_clusters_durable(:g, [cluster])
    [request(:cluster_connect_barrier)]
  end

  defp step({:join, cluster, key}, _side),
    do: [request({:join, cluster, Data.local_cluster_epoch(:g, cluster), key, self(), %{}})]

  defp step({:join, key}, _side),
    do: [request({:join, nil, Data.generation(:g), key, self(), %{}})]

  defp step(:read, side) do
    {lnode, _rnode} = Process.get(:nodes)

    [
      {blue(ask(shard(side, :left), :blue), lnode), blue(ask(shard(side, :right), :blue), lnode)}
    ]
  end

  defp step(:room, side),
    do: [{room(ask(shard(side, :left), :read)), room(ask(shard(side, :right), :read))}]

  defp step(:discovery, side) do
    {_lnode, rnode} = Process.get(:nodes)
    [ask(shard(side, :left), {:discovery, rnode})]
  end

  defp step({:clock, ms}, _side) do
    :ok = ask(@shard, {:clock, ms})
    []
  end

  defp step({:hold, ms}, _side) do
    :ok = ask(@shard, {:hold, ms})
    []
  end

  defp step({:hold_b, ms}, _side) do
    :ok = ask(:g_replica_1, {:hold, ms})
    []
  end

  defp step(:watch, _side) do
    Process.put(:watched, Process.monitor(Process.whereis(@shard)))
    []
  end

  defp step(:restart, side) do
    ref = Process.get(:watched)
    receive do: ({:DOWN, ^ref, :process, _pid, _reason} -> :ok)
    time = if side == :left, do: 1, else: 2
    {:ok, _pid} = GenServer.start(Fix.GroupProcShard, {time, Process.whereis(:g_data)})
    []
  end

  defp step(:now, _side) do
    send(Process.get(:killer), :now)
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

  # Kills shard 0 of its node, once, at any moment after a client's :now.
  def killer do
    receive do: (:now -> :ok)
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

  defp blue({members, routes}, lnode) do
    {Enum.map(members, &if(&1 == self(), do: :me, else: :someone)),
     routes |> Enum.map(&if(&1 == lnode, do: :left, else: :right)) |> Enum.sort()}
  end

  defp room({members, _owner}),
    do: Enum.map(members, &if(&1 == self(), do: :me, else: :someone))
end

# The laws of the controls of issue 33 (the others are step 104's).
defmodule Fix.GroupDataProcProps do
  # A lease has ended and nobody has connected: the discovery is over and
  # both shards 0 have the right client's member.
  def back_after_expiry(view) do
    Fix.GroupIssue33Props.answers(view) ==
      {{:ok, [{1, false, true}]}, {:ok, [:ok, {[:me], [:me]}]}}
  end
end
