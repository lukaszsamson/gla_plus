# For the scenario of test/step97_group_restart_test.exs in which the
# left shard keeps one record of its journal, so that a record the right
# shard misses is gone and the left one sends a snapshot instead
# (`send_replica_snapshot/4`). Beside test/fixtures/group_restart.ex.
defmodule Fix.GroupRestartSnapshot do
  alias Group.Replica
  @compile {:no_warn_undefined, [Replica, Fix.GroupShard]}

  # `Group.get_config/1` (the persistent term Group.Supervisor puts):
  # `replicated_oplog_max_entries: 1`, else as Fix.GroupShard.config/0
  def get_config(_name),
    do: Map.put(Fix.GroupShard.config(), :replicated_oplog_max_entries, 1)

  # replica.ex:5159, `spawn/1` of the worker that reads the rows of a
  # snapshot and sends its chunks: the function is run by the shard, at
  # once. A process of its own would read the shard's tables, and tables
  # used by two processes are a step for every use (`shared_ets`). What
  # this leaves out: the shard going on while the worker reads (the
  # worker checks at its end that the head has not moved, and the shard
  # starts no second worker while one lives).
  def spawn_inline(fun) do
    fun.()
    self()
  end

  def stubs do
    %{
      {Group, :get_config, 1} => {__MODULE__, :get_config},
      {:erlang, :spawn, 1} => {__MODULE__, :spawn_inline}
    }
  end

  # what step 94 replaced by a stub that raises, or by one that says no
  # snapshot is on its way, and is the code's own here
  def unstub do
    [
      {Replica, :send_replica_snapshot, 4},
      {Replica, :stage_replica_snapshot_chunk, 7},
      {Replica, :stage_replica_snapshot_commit, 7},
      {Replica, :expire_stale_snapshot_transfers, 1},
      {Replica, :discard_snapshot_transfers_for_source, 2},
      {Replica, :discard_snapshot_transfers_for_streams, 2},
      {Replica, :discard_snapshot_send_offsets_for_target, 2},
      {Replica, :discard_snapshot_send_offsets_for_streams, 2},
      {Replica, :discard_snapshot_send_offsets_for_target_stream, 3}
    ]
  end
end
