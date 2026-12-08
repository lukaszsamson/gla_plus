# Step 111, item 2: a peer repaired by its journal or by a snapshot
# (test/step111_group_laws_test.exs). Step 94's two shards and clients
# (Fix.GroupTwo), the snapshot code the code's own as in step 97's
# snapshot scenario (Fix.GroupRestartSnapshot), and two counters in each
# shard that say which way it repaired and was repaired.
defmodule Fix.GroupRepairPaths do
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Data, Fix.GroupTwo, Fix.GroupShard, Fix.GroupRestartSnapshot]}

  ## the counters (stubs of two functions of Group.Replica.Data, each the
  ## original with a count in the calling shard's process dictionary)

  # data.ex:917, called by `replica_repair/4` only (replica.ex:5078): the
  # records of the journal from `from_seq` on, for a peer that asked for
  # them. A run that is not empty is a repair by the journal.
  def replica_records(_name, _shard, _stream_id, _from_seq, limit) when limit <= 0, do: []

  def replica_records(name, shard, stream_id, from_seq, limit) do
    records =
      Data.replica_oplog_table(name, shard)
      |> :ets.select(
        [{{{stream_id, :"$1"}, :_, :"$2"}, [{:>=, :"$1", from_seq}], [{{:"$1", :"$2"}}]}],
        limit
      )
      |> case do
        :"$end_of_table" -> []
        {records, _continuation} -> records
      end

    if records != [], do: Process.put(:fix_journal_runs, Process.get(:fix_journal_runs, 0) + 1)
    records
  end

  # data.ex:1004, called by `commit_snapshot_transfer/5` only
  # (replica.ex:4649): a snapshot of a peer's stream is installed.
  def begin_replica_snapshot_install(name, shard, stream_id, snapshot_seq) do
    Process.put(:fix_snapshots, Process.get(:fix_snapshots, 0) + 1)

    :ets.insert(
      Data.replica_cursor_table(name, shard),
      {stream_id, {:snapshot_installing, snapshot_seq}}
    )

    :ok
  end

  def counters do
    %{
      {Data, :replica_records, 5} => {__MODULE__, :replica_records},
      {Data, :begin_replica_snapshot_install, 4} => {__MODULE__, :begin_replica_snapshot_install}
    }
  end

  # `Group.get_config/1`: the journal as the default has it (65 536
  # records) or of one record (`replicated_oplog_max_entries: 1`)
  def journal_config(_name), do: Fix.GroupShard.config()

  def snapshot_config(_name),
    do: Map.put(Fix.GroupShard.config(), :replicated_oplog_max_entries, 1)

  # What is replaced beside step 94's: the counters, the configuration,
  # and the worker of a snapshot run by the shard
  # (Fix.GroupRestartSnapshot.spawn_inline/1). Both paths have the same
  # stubs but the configuration.
  def stubs(path) do
    counters()
    |> Map.put({:erlang, :spawn, 1}, {Fix.GroupRestartSnapshot, :spawn_inline})
    |> Map.put({Group, :get_config, 1}, {__MODULE__, :"#{path}_config"})
  end

  ## clients

  # Fix.GroupTwo.client/5, and
  #
  #   :paths   what each shard counted: {left, right}, each {snapshots it
  #            installed, journal runs it sent to repair the peer}
  def client(mine, left, right, other, steps) do
    Enum.flat_map(steps, fn
      :paths -> [{paths(left), paths(right)}]
      step -> Fix.GroupTwo.client(mine, left, right, other, [step])
    end)
  end

  defp paths(shard) do
    send(shard, {:fix_paths, self()})
    receive do: ({:fix_paths, ^shard, counts} -> counts)
  end
end

# A Fix.GroupTwoShard that can also be asked for its counters.
defmodule Fix.GroupRepairShard do
  @compile {:no_warn_undefined, [Fix.GroupTwoShard]}

  def init(time), do: Fix.GroupTwoShard.init(time)

  def handle_info({:fix_paths, from}, state) do
    send(
      from,
      {:fix_paths, self(), {Process.get(:fix_snapshots, 0), Process.get(:fix_journal_runs, 0)}}
    )

    {:noreply, state}
  end

  def handle_info(message, state), do: Fix.GroupTwoShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}
end

defmodule Fix.GroupRepairPathsProps do
  # The two clients answer [register, join, signal, claims, read] (and
  # the left one :paths after); `{:pid, :lcl}` is :l, `{:pid, :rcl}` :r.
  def answers(view), do: {Map.get(view.result, :lcl), Map.get(view.result, :rcl)}

  # The part of a client's answers the law looks at: {name, registered,
  # told, claims, read}
  defp parts(name, {:ok, [register, _join, signal, claims, read | _paths]}),
    do: {name, register, signal, claims, read}

  defp parts(name, _other), do: {name, :no_end}

  # The law, the same for both paths: after the repair and quiet,
  #
  #   * both shards have the same claims of "k" and name the same owner,
  #     as each client read them;
  #   * a client that was answered :ok was sent the conflict signal if and
  #     only if it does not own "k" at the end ("who was told it lost");
  #   * "k" has an owner: both claimants are alive and neither gave it up.
  #
  # Nothing in it is about how the shards repaired.
  def repaired_alike(view) do
    {l, r} = answers(view)
    left = parts(:l, l)
    right = parts(:r, r)

    case {left, right} do
      {{:l, :ok, ltold, {same, same}, {{_, owner}, {_, owner}} = lread},
       {:r, :ok, rtold, {same, same}, rread}} ->
        lread == rread and owner != nil and told?(ltold) == (owner != :l) and
          told?(rtold) == (owner != :r)

      _ ->
        false
    end
  end

  defp told?({:signal, {:group_registry_conflict, "k", _meta}}), do: true
  defp told?(_other), do: false

  # what the left client read of the counters, {left, right}
  def paths(view) do
    case Map.get(view.result, :lcl) do
      {:ok, answers} -> List.last(answers)
      _ -> nil
    end
  end

  # the answers without the counters (to compare the two paths)
  def without_paths({{:ok, l}, r}), do: {{:ok, Enum.drop(l, -1)}, r}

  # what both paths end with (without the counters): the right client,
  # with the later time, keeps "k" on both nodes; the left one was told
  # it lost; both are members of "room" on both nodes
  def expected do
    owner = [{[:r], [:r]}, {{[:l, :r], :r}, {[:l, :r], :r}}]

    {{:ok, [:ok, :ok, {:signal, {:group_registry_conflict, "k", %{}}}] ++ owner},
     {:ok, [:ok, :ok, :no_signal] ++ owner}}
  end
end
