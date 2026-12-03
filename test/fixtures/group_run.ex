# What the one-shard scenario of test/step90_group_test.exs puts in place
# of the node, the clock and Data's own process. The two-shard scenarios
# of test/step94_group_two_shards_test.exs use it too
# (test/fixtures/group_two.ex has what they change).
defmodule Fix.GroupStub do
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Data]}

  def monitor_nodes(_flag), do: :ok
  def phash2(_term, _range), do: 0
  def system_time, do: Process.get(:group_time, 1)
  def monotonic_time(_unit), do: 0
  def new_generation, do: {1, make_ref()}

  def send_nosuspend(dest, msg, _opts) do
    send(dest, msg)
    true
  end

  # Data's requests, answered in the calling process (the shard owns the
  # tables here, see Fix.GroupShard)
  def data_call(_server, request, _timeout) do
    {:reply, reply, _state} =
      Data.handle_call(request, {self(), :ref}, %{name: :g, num_shards: 1})

    reply
  end

  def identity(state), do: state
  def no_subscribers(_name, _cluster, _pattern), do: []
  def queue_len(_pid, :message_queue_len), do: {:message_queue_len, 0}

  def stubs do
    %{
      {:net_kernel, :monitor_nodes, 1} => {__MODULE__, :monitor_nodes},
      {:erlang, :phash2, 2} => {__MODULE__, :phash2},
      {:erlang, :send_nosuspend, 3} => {__MODULE__, :send_nosuspend},
      {System, :system_time, 0} => {__MODULE__, :system_time},
      # (System.system_time/0 is inlined by the compiler)
      {:erlang, :system_time, 0} => {__MODULE__, :system_time},
      {System, :monotonic_time, 1} => {__MODULE__, :monotonic_time},
      {Group.Replica.WireProtocol, :new_generation, 0} => {__MODULE__, :new_generation},
      {GenServer, :call, 3} => {__MODULE__, :data_call},
      {Group.Replica, :lookup_subscribers, 3} => {__MODULE__, :no_subscribers}
    }
  end
end

# Parts of Group.Replica a scenario of the default cluster with a journal
# that is never pruned does not use. Each stub either does what the
# replaced function does in that configuration and raises otherwise (the
# clause does not match), or raises: a run that reaches one ends as a
# crash, so a pass says none was reached.
defmodule Fix.GroupPrune do
  @replica Group.Replica
  @data Group.Replica.Data

  # the receive and send buffers are empty between callbacks when the
  # flush intervals are 0 (every enqueue flushes)
  def empty(
        %{
          pending_replicated_pg_len: 0,
          pending_replicated_registry_len: 0,
          pending_replica_broadcast_len: 0
        } = state
      ),
      do: state

  def no_snapshot1(%{snapshot_transfers: t, snapshot_send_offsets: o} = state)
      when map_size(t) == 0 and map_size(o) == 0,
      do: state

  def no_snapshot2(%{snapshot_transfers: t, snapshot_send_offsets: o} = state, _a)
      when map_size(t) == 0 and map_size(o) == 0,
      do: state

  def no_snapshot3(%{snapshot_transfers: t, snapshot_send_offsets: o} = state, _a, _b)
      when map_size(t) == 0 and map_size(o) == 0,
      do: state

  def identity(state), do: state
  def ok2(_a, _b), do: :ok
  def no_events(state), do: {state, []}

  # a peer's generation does not change, no cluster epoch closes
  def same_generation(state, _node, nil, _generation), do: state
  def same_generation(state, _node, generation, generation), do: state
  def none_closed(state, _node, []), do: state
  def none_superseded(state, _node, _epochs, []), do: state

  # one message a turn
  def one_request(acc, _remaining), do: Enum.reverse(acc)
  def one_down(acc, monitors, _remaining), do: {Enum.reverse(acc), monitors}
  def never_defer(state, _defer?), do: state

  def unreached2(_a, _b), do: raise("not in this scenario")
  def unreached3(_a, _b, _c), do: raise("not in this scenario")
  def unreached4(_a, _b, _c, _d), do: raise("not in this scenario")
  def unreached7(_a, _b, _c, _d, _e, _f, _g), do: raise("not in this scenario")
  def unreached10(_a, _b, _c, _d, _e, _f, _g, _h, _i, _j), do: raise("not in this scenario")

  def stubs do
    %{
      {@replica, :flush_pending_replicated_message_barrier, 1} => {__MODULE__, :empty},
      {@replica, :flush_pending_replicated_barrier, 1} => {__MODULE__, :empty},
      {@replica, :flush_pending_replicated_pg_barrier, 1} => {__MODULE__, :empty},
      {@replica, :flush_pending_replicated_registry_barrier, 1} => {__MODULE__, :empty},
      {@replica, :flush_pending_replicated_sender_barrier, 1} => {__MODULE__, :empty},
      {@replica, :flush_pending_replicated_registry, 1} => {__MODULE__, :empty},
      {@replica, :expire_stale_snapshot_transfers, 1} => {__MODULE__, :no_snapshot1},
      {@replica, :discard_snapshot_transfers_for_source, 2} => {__MODULE__, :no_snapshot2},
      {@replica, :discard_snapshot_transfers_for_streams, 2} => {__MODULE__, :no_snapshot2},
      {@replica, :discard_snapshot_send_offsets_for_target, 2} => {__MODULE__, :no_snapshot2},
      {@replica, :discard_snapshot_send_offsets_for_streams, 2} => {__MODULE__, :no_snapshot2},
      {@replica, :discard_snapshot_send_offsets_for_target_stream, 3} =>
        {__MODULE__, :no_snapshot3},
      # (time does not move: no lease ends)
      {@replica, :expire_stale_replica_peers, 1} => {__MODULE__, :identity},
      # a shard that starts with empty tables has nothing to repair or replay
      {@replica, :replay_local_journal, 1} => {__MODULE__, :identity},
      {@replica, :rebuild_registry_projections, 1} => {__MODULE__, :no_events},
      {@replica, :rebuild_monitors, 1} => {__MODULE__, :identity},
      {@data, :repair_local_replica_journal, 2} => {__MODULE__, :ok2},
      {@data, :repair_shard_indexes, 2} => {__MODULE__, :ok2},
      # nobody monitors (Group.monitor/3): no events are sent
      {@replica, :notify_monitors, 2} => {__MODULE__, :ok2},
      {@replica, :log, 2} => {__MODULE__, :ok2},
      {@replica, :log_verbose, 2} => {__MODULE__, :ok2},
      {@replica, :log_once, 2} => {__MODULE__, :ok2},
      {@replica, :log_replicated_pg_op, 2} => {__MODULE__, :ok2},
      {@replica, :log_replicated_registry_op, 2} => {__MODULE__, :ok2},
      {@replica, :maybe_purge_remote_generation, 4} => {__MODULE__, :same_generation},
      {@replica, :purge_closed_remote_epochs, 3} => {__MODULE__, :none_closed},
      {@replica, :purge_superseded_remote_streams, 4} => {__MODULE__, :none_superseded},
      {@replica, :purge_superseded_remote_streams, 3} => {__MODULE__, :unreached3},
      {@replica, :accepted_replica_cluster_epochs, 4} => {__MODULE__, :unreached4},
      {@replica, :do_cluster_connect, 2} => {__MODULE__, :unreached2},
      {@replica, :do_cluster_connect, 3} => {__MODULE__, :unreached3},
      {@replica, :do_cluster_connect, 4} => {__MODULE__, :unreached4},
      {@replica, :do_cluster_disconnect, 2} => {__MODULE__, :unreached2},
      {@replica, :do_cluster_disconnect, 3} => {__MODULE__, :unreached3},
      {@replica, :do_cluster_disconnect, 4} => {__MODULE__, :unreached4},
      {@replica, :expire_replica_peer, 2} => {__MODULE__, :unreached2},
      {@replica, :send_replica_snapshot, 4} => {__MODULE__, :unreached4},
      {@replica, :stage_replica_snapshot_chunk, 7} => {__MODULE__, :unreached7},
      {@replica, :stage_replica_snapshot_commit, 7} => {__MODULE__, :unreached7},
      {@replica, :send_replica_repair_records, 3} => {__MODULE__, :unreached3},
      {@replica, :resolve_replicated_registry_conflict, 10} => {__MODULE__, :unreached10}
    }
  end

  # The turns in which a shard takes messages out of their order of
  # arrival, replaced by "nothing else is waiting": every callback handles
  # one message. What this leaves out is in the test's @moduledoc.
  def in_order do
    %{
      {@replica, :take_priority_turn, 1} => {__MODULE__, :identity},
      {@replica, :take_one_local_request_turn, 1} => {__MODULE__, :identity},
      {@replica, :take_incoming_turn, 1} => {__MODULE__, :identity},
      {@replica, :collect_local_request_messages, 2} => {__MODULE__, :one_request},
      {@replica, :collect_local_process_downs, 3} => {__MODULE__, :one_down},
      {@replica, :defer_incoming, 2} => {__MODULE__, :never_defer}
    }
  end
end

# One shard of a Group instance with the tables of its own: init/1 is
# Group.Replica.Data.init/1 and then Group.Replica.init/1, every callback
# is Group.Replica's.
defmodule Fix.GroupShard do
  alias Group.Replica
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Replica, Data]}
  @name :g

  def atoms, do: [:g_replica_0 | Fix.GroupData.atoms()]

  def config do
    %{
      num_shards: 1,
      log: false,
      replicated_pg_receiver_buffer_size: 64,
      replicated_pg_receiver_flush_interval: 0,
      replicated_registry_receiver_buffer_size: 64,
      replicated_registry_receiver_flush_interval: 0,
      replicated_sender_buffer_size: 64,
      replicated_sender_flush_interval: 0,
      busy_dist_retry_attempts: 300,
      busy_dist_retry_interval: 1_000,
      replicated_pg_receiver_local_request_quota: 8,
      replica_transport: {Group.Transport.DistErl, []},
      replicated_oplog_max_entries: 65_536,
      replicated_snapshot_chunk_target_bytes: 1_048_576,
      replicated_anti_entropy_interval: 1_000,
      replicated_peer_lease_timeout: 15_000
    }
  end

  def init(time) do
    Process.put(:group_time, time)
    :persistent_term.put({Group, @name}, config())
    {:ok, _} = Data.init({@name, 1})
    true = Process.register(self(), :g_replica_0)
    Replica.init(name: @name, shard_index: 0, num_shards: 1)
  end

  # what the shard has: {members of "room", who is registered as "k"}
  def read do
    members = Data.pg_members(@name, 0, nil, "room") |> Enum.map(&elem(&1, 0)) |> Enum.sort()

    registered =
      case Data.registry_lookup(@name, 0, nil, "k") do
        nil -> nil
        entry -> elem(entry, 0)
      end

    {members, registered}
  end

  # (asked for with messages: GenServer.call/3 is Data's in this scenario)
  def handle_info({:fix_read, from}, state) do
    send(from, {:fix_read, self(), read()})
    {:noreply, state}
  end

  def handle_info({:fix_generation, from}, state) do
    send(from, {:fix_generation, self(), Data.generation(@name)})
    {:noreply, state}
  end

  def handle_info(message, state), do: Replica.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}
end

defmodule Fix.GroupRun do
  alias Group.Replica
  @compile {:no_warn_undefined, [Group, Replica]}

  def request(shard, request), do: Replica.local_request(shard, request, :infinity)

  def generation(shard) do
    send(shard, {:fix_generation, self()})
    receive do: ({:fix_generation, ^shard, generation} -> generation)
  end

  def join(shard, key) do
    request(shard, {:join, nil, generation(shard), key, self(), %{}})
  end

  def read(shard) do
    send(shard, {:fix_read, self()})
    receive do: ({:fix_read, ^shard, answer} -> answer)
  end

  # one node, one shard: join, read
  def solo(shard) do
    :ok = join(shard, "room")
    read(shard) == {[self()], nil}
  end
end
