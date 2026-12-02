# ETS functions the checker does not have, written with the ones it has.
# Each is one step of the calling process here; on the BEAM
# `update_counter/4` is atomic for the row, the others are not.
defmodule Fix.GroupEts do
  def update_counter(table, key, ops, default) do
    row =
      case :ets.lookup(table, key) do
        [row] -> row
        [] -> default
      end

    {row, values} =
      Enum.reduce(List.wrap(ops), {row, []}, fn {pos, incr}, {row, values} ->
        value = elem(row, pos - 1) + incr
        {put_elem(row, pos - 1, value), [value | values]}
      end)

    true = :ets.insert(table, row)
    if is_list(ops), do: Enum.reverse(values), else: hd(values)
  end

  def delete_all_objects(table) do
    for row <- :ets.tab2list(table), do: :ets.delete_object(table, row)
    true
  end

  def safe_fixtable(_table, _fix), do: true

  def next(table, key) do
    keys = for row <- :ets.tab2list(table), elem(row, 0) > key, do: elem(row, 0)
    if keys == [], do: :"$end_of_table", else: Enum.min(keys)
  end

  def prev(table, key) do
    keys = for row <- :ets.tab2list(table), elem(row, 0) < key, do: elem(row, 0)
    if keys == [], do: :"$end_of_table", else: Enum.max(keys)
  end

  def stubs do
    %{
      {:ets, :update_counter, 4} => {__MODULE__, :update_counter},
      {:ets, :delete_all_objects, 1} => {__MODULE__, :delete_all_objects},
      {:ets, :safe_fixtable, 2} => {__MODULE__, :safe_fixtable},
      {:ets, :next, 2} => {__MODULE__, :next},
      {:ets, :prev, 2} => {__MODULE__, :prev}
    }
  end
end

# Searches around the UNMODIFIED Group.Replica.Data (phoenixframework/group):
# the module that owns every ETS table of a Group instance. One process
# creates the tables with Data's own init/1 and then calls Data's public
# functions, or Data.handle_call/3 as a plain function, for the requests a
# shard sends it. What happens next is a GlaPlus.Model.choose/1.
defmodule Fix.GroupData do
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Data]}

  @name :g
  @remote :b@remote
  @shard 0

  # atoms the library makes at run time (table names)
  def atoms,
    do: [
      :g_data,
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
      :g_s1_reg_by_key,
      :g_s1_reg_by_pid,
      :g_s1_reg_claim_by_key,
      :g_s1_reg_claim_by_pid,
      :g_s1_pg_by_key,
      :g_s1_pg_by_pid,
      :g_s1_pg_counts,
      :g_s1_replica_stream_meta,
      :g_s1_replica_oplog,
      :g_s1_replica_oplog_order,
      :g_s1_replica_cursor,
      :g_cluster_nodes,
      :g_node_clusters,
      :g_cluster_leases,
      :g_replication_meta,
      :g_local_cluster_epochs,
      :g_closed_local_cluster_epochs,
      :g_remote_cluster_epochs
    ]

  # WireProtocol.new_generation/0 without the unique integer and the reference
  def generation, do: {1, :local}

  defp tables(shards) do
    {:ok, state} = Data.init({@name, shards})
    state
  end

  # ---------------------------------------------------------------------
  # 1. The membership count projection (`pg_counts`).
  #
  # README: "`pg_counts` is a derived projection of resident `pg_by_key`
  # rows. Inserts, metadata rejoins, duplicate replication, deletes, peer
  # eviction, and exact snapshot replacement update it from the actual
  # before/after membership diff."
  #
  # Two members of one process: "a/x" owned by this node, "a/y" by the
  # remote node. `steps` times the checker chooses one of the ways a shard
  # changes memberships. After every step the counts Data answers with
  # (exact, prefix "a/", each total and local) must be the rows there are,
  # and the reverse index must have the same rows.
  def counts(steps) do
    _ = tables(1)
    count_steps(self(), steps)
  end

  def count_ops,
    do: [
      :join_x,
      :rejoin_x,
      :join_y,
      :join_many,
      :leave_x,
      :leave_many,
      :nodedown,
      :down,
      :evict_origin
    ]

  defp count_steps(_pid, 0), do: :ok

  defp count_steps(pid, n) do
    local = node()

    op = GlaPlus.Model.choose(count_ops())

    case op do
      :join_x ->
        Data.pg_insert(@name, @shard, nil, "a/x", pid, %{v: 1}, 1, local)

      :rejoin_x ->
        Data.pg_insert(@name, @shard, nil, "a/x", pid, %{v: 2}, 2, local)

      :join_y ->
        Data.pg_insert(@name, @shard, nil, "a/y", pid, %{v: 1}, 1, @remote)

      # one batch that names a membership twice
      :join_many ->
        Data.pg_insert_many(@name, @shard, [
          {nil, "a/x", pid, %{v: 3}, 3, local},
          {nil, "a/y", pid, %{v: 3}, 3, @remote},
          {nil, "a/x", pid, %{v: 4}, 4, local}
        ])

      :leave_x ->
        Data.pg_delete(@name, @shard, nil, "a/x", pid)

      :leave_many ->
        Data.pg_delete_many(@name, @shard, [
          {nil, "a/x", pid},
          {nil, "a/y", pid},
          {nil, "a/x", pid}
        ])

      # what a shard does with the rows of a node that went down
      :nodedown ->
        Data.purge_node(@name, @shard, @remote)

      # ... of processes that ended
      :down ->
        Data.delete_all_for_pids(@name, @shard, [pid])

      # ... of an origin whose stream was superseded
      :evict_origin ->
        Data.delete_pg_for_origin_cluster(@name, @shard, nil, @remote)
    end

    case counts_wrong(pid) do
      nil -> count_steps(pid, n - 1)
      wrong -> {:wrong, op, wrong}
    end
  end

  defp counts_wrong(pid) do
    local = node()
    rows = :ets.tab2list(Data.pg_by_key_table(@name, @shard))
    by_pid = :ets.tab2list(Data.pg_by_pid_table(@name, @shard))
    x = for {{nil, "a/x", _}, _, _, n} <- rows, do: n
    y = for {{nil, "a/y", _}, _, _, n} <- rows, do: n
    all = x ++ y
    mine = fn nodes -> length(Enum.filter(nodes, &(&1 == local))) end

    answers = [
      {:x, Data.pg_count(@name, @shard, nil, "a/x"), length(x)},
      {:y, Data.pg_count(@name, @shard, nil, "a/y"), length(y)},
      {:prefix, Data.pg_count_by_prefix(@name, 1, nil, "a/"), length(all)},
      {:local_x, Data.local_pg_count(@name, @shard, nil, "a/x"), mine.(x)},
      {:local_y, Data.local_pg_count(@name, @shard, nil, "a/y"), mine.(y)},
      {:local_prefix, Data.local_pg_count_by_prefix(@name, 1, nil, "a/"), mine.(all)},
      {:members_x, length(Data.pg_members(@name, @shard, nil, "a/x")), length(x)},
      {:reverse, Enum.sort(for({{p, c, k}, m, t, n} <- by_pid, do: {{c, k, p}, m, t, n})),
       Enum.sort(rows)},
      {:by_pid, length(elem(Data.entries_for_pids(@name, @shard, [pid]), 1)), length(all)}
    ]

    Enum.find(answers, fn {_what, answered, there} -> answered != there end)
  end

  # ---------------------------------------------------------------------
  # 2. The journal of a shard's own writes (`replica_stream_meta`,
  # `replica_oplog`, `replica_oplog_order`).
  #
  # README: "Every local mutation is first appended to a stream ... and a
  # strictly increasing sequence number", "Oplog memory is bounded locally
  # and independently of slow peers", "If the requested sequence is older
  # than the bounded oplog floor, the origin sends an exact snapshot".
  # GroupAntiEntropy.tla: BoundedJournal.
  #
  # Two streams of one shard (the default cluster and a named one). The
  # checker chooses appends to either, each applied at once (as
  # `finish_local_replica_record` does) or left unapplied (the window a
  # shard crash leaves), and prunes to `max` entries. After every step,
  # for each stream:
  #
  #   * floor <= head + 1, applied <= head, and no record is pruned before
  #     it is applied (floor <= applied + 1);
  #   * every sequence from the floor to the head is retained, with what
  #     was appended;
  #   * the repair a peer at any cursor would get is right: from a cursor
  #     at or above floor - 1, `replica_records/5` begins exactly at
  #     cursor + 1 and runs without a gap to the head;
  #   * after a prune with nothing unapplied, no more than `max` records
  #     are retained.
  def journal(steps, max) do
    _ = tables(1)
    journal_steps(steps, max, %{a: [], b: []})
  end

  defp stream(:a), do: {@name, :a@local, generation(), @shard, nil, generation()}
  defp stream(:b), do: {@name, :a@local, generation(), @shard, "named", :epoch1}

  def journal_ops,
    do: [{:append, :a, true}, {:append, :b, true}, {:append, :a, false}, {:apply, :a}, :prune]

  defp journal_steps(0, _max, _log), do: :ok

  defp journal_steps(n, max, log) do
    op = GlaPlus.Model.choose(journal_ops())

    log =
      case op do
        {:append, s, apply?} ->
          mutations = [{:leave, nil, "k", self(), %{}, length(log[s]) + 1}]
          {seq, ^mutations} = Data.append_replica_record(@name, @shard, stream(s), mutations)
          if apply?, do: :ok = Data.mark_local_replica_applied(@name, @shard, stream(s), seq)
          Map.put(log, s, log[s] ++ [{seq, mutations}])

        {:apply, s} ->
          {_floor, head, _applied} = Data.replica_stream_head(@name, @shard, stream(s))
          :ok = Data.mark_local_replica_applied(@name, @shard, stream(s), head)
          log

        :prune ->
          :ok = Data.prune_replica_oplog(@name, @shard, max)
          log
      end

    case journal_wrong(log, max, op) do
      nil -> journal_steps(n - 1, max, log)
      wrong -> {:wrong, op, wrong}
    end
  end

  defp journal_wrong(log, max, op) do
    heads =
      for s <- [:a, :b], do: {s, Data.replica_stream_head(@name, @shard, stream(s)), log[s]}

    unapplied = Enum.any?(heads, fn {_s, {_floor, head, applied}, _log} -> applied < head end)
    retained = :ets.info(Data.replica_oplog_table(@name, @shard), :size)

    Enum.find_value(heads, fn {s, {floor, head, applied}, appended} ->
      kept = Enum.filter(appended, fn {seq, _} -> seq >= floor end)

      cond do
        head != length(appended) -> {s, :head, head}
        floor > head + 1 or floor < 1 -> {s, :floor, floor, head}
        applied > head -> {s, :applied, applied, head}
        floor > applied + 1 -> {s, :pruned_unapplied, floor, applied}
        Data.replica_records(@name, @shard, stream(s), floor, 64) != kept -> {s, :retained, floor}
        repair_wrong(s, floor, head, appended) -> {s, :repair, floor, head}
        true -> nil
      end
    end) || if(op == :prune and not unapplied and retained > max, do: {:unbounded, retained})
  end

  # for every cursor a peer can have: what `Group.Replica.replica_repair/4`
  # reads for it
  defp repair_wrong(s, floor, head, appended) do
    Enum.any?(0..head//1, fn cursor ->
      next = cursor + 1

      next <= head and next >= floor and
        Data.replica_records(@name, @shard, stream(s), next, 64) !=
          Enum.filter(appended, fn {seq, _} -> seq >= next end)
    end)
  end

  # ---------------------------------------------------------------------
  # 3. Remote authority: what a node believes about a peer's generation
  # and cluster-epoch revision, and which of its lanes (shards) may take
  # the peer's data. All of it is rows of `replication_meta`, written
  # only inside Data's callbacks.
  #
  # AuthorityHint.tla: EnabledLaneMatchesExactAuthority,
  # NoLaneWithoutExactAuthority, HintRequiresPriorExactAuthority,
  # AppliedAuthorityRespectsItsFence; README: "delayed old exact/view
  # installs cannot re-enable a lane", "after complete retirement, delayed
  # heartbeats and lane hellos cannot recreate authority".
  #
  # The peer has generations 1 and 2 and revisions 0..2. The checker
  # chooses, `steps` times, one of the requests shards send to Data, with
  # any of these values (so also every stale and reordered one):
  #
  #   {:exact, gen, rev}       a full hello (put_remote_replica_info)
  #   {:hint, gen, rev}        a heartbeat or lane hello
  #                            (observe_remote_replica_hint)
  #   {:incr, gen, from, rev}  an incremental cluster control
  #                            (put_remote_cluster_epochs)
  #   {:gap, rev}              a control with a gap
  #                            (observe_remote_cluster_epoch_revision)
  #   {:read, lane}            a lane reads the authority, as
  #                            `install_replica_view/3` does, ...
  #   {:view, lane}            ... and later asks Data to install what it
  #                            read (put_remote_view_info)
  #   {:expire, lane}          a lane's lease ends
  #                            (expire_remote_replica_lane)
  #   {:nodedown, lane}        (delete_remote_replica_info)
  #
  # After every step, with "enabled" what `Group.Replica.replica_view_current?/2`
  # computes from Data's rows:
  #
  #   * an enabled lane has the newest authority Data was ever told of
  #     since the peer was last retired, generation and revision
  #     (`newest/2` below keeps that maximum beside the code);
  #   * the exact revision is never above the applied one, and the applied
  #     one never above the hinted one of the same generation;
  #   * a hint is there only with a generation;
  #   * with no generation no lane is enabled and no cluster epoch row is
  #     left;
  #   * the installed authority (generation, applied revision) never goes
  #     back to an older one while the peer is known.
  @gens [{1, :r1}, {2, :r2}]

  def authority(steps) do
    state = tables(2)
    authority_steps(steps, state, %{0 => nil, 1 => nil}, nil, nil)
  end

  def requests do
    for(g <- @gens, r <- [0, 1, 2], do: {:exact, g, r}) ++
      for(g <- @gens, r <- [1, 2], do: {:hint, g, r}) ++
      [{:incr, {1, :r1}, 0, 1}, {:incr, {1, :r1}, 1, 2}, {:incr, {2, :r2}, 0, 1}, {:gap, 2}] ++
      for(lane <- [0, 1], kind <- [:read, :view, :expire], do: {kind, lane}) ++
      [{:nodedown, 0}, {:nodedown, 1}]
  end

  defp call(request, state) do
    {:reply, reply, ^state} = Data.handle_call(request, {self(), :ref}, state)
    reply
  end

  defp authority_steps(0, _state, _read, _newest, _installed), do: :ok

  defp authority_steps(n, state, read, newest, installed) do
    op = GlaPlus.Model.choose(requests())

    {read, newest} =
      case op do
        {:exact, gen, rev} ->
          case call(
                 {:put_remote_replica_info, 0, @remote, gen, rev, [{"named", {gen, rev}}]},
                 state
               ) do
            :stale -> {read, newest}
            {_old_generation, _stale_epochs} -> {read, newest(newest, {gen, rev})}
          end

        {:hint, gen, rev} ->
          if call({:observe_remote_replica_hint, @remote, gen, rev}, state),
            do: {read, newest(newest, {gen, rev})},
            else: {read, newest}

        {:incr, gen, from, rev} ->
          case call(
                 {:put_remote_cluster_epochs, 0, @remote, gen, from, rev,
                  [{"named", {gen, rev}}]},
                 state
               ) do
            :stale -> {read, newest}
            {:ok, _stale_epochs} -> {read, newest(newest, {gen, rev})}
          end

        {:gap, rev} ->
          # a shard sends this only for a peer whose generation it knows
          gen = Data.remote_generation(@name, @remote)

          if gen do
            :ok = call({:observe_remote_cluster_epoch_revision, @remote, rev}, state)
            {read, newest(newest, {gen, rev})}
          else
            {read, newest}
          end

        {:read, lane} ->
          {Map.put(read, lane, {
             Data.remote_generation(@name, @remote),
             Data.remote_cluster_epoch_exact_revision(@name, @remote),
             Data.remote_cluster_epoch_observed_revision(@name, @remote)
           }), newest}

        {:view, lane} ->
          case read[lane] do
            {gen, exact, observed} when gen != nil ->
              _ = call({:put_remote_view_info, lane, @remote, gen, exact, observed}, state)
              {read, newest}

            _ ->
              {read, newest}
          end

        {:expire, lane} ->
          case call({:expire_remote_replica_lane, lane, @remote}, state) do
            :node_retired -> {read, nil}
            :lane_retired -> {read, newest}
          end

        {:nodedown, lane} ->
          :ok = call({:delete_remote_replica_info, lane, @remote}, state)
          {read, if(lane == 0, do: nil, else: newest)}
      end

    now = installed()

    cond do
      wrong = authority_wrong(newest) ->
        {:wrong, op, wrong}

      # (newest is nil when the peer was retired in this step)
      newest != nil and installed != nil and now != nil and newest(now, installed) != now ->
        {:wrong, op, {:authority_went_back, installed, now}}

      true ->
        authority_steps(n - 1, state, read, newest, if(newest, do: now))
    end
  end

  # the authority Data has installed: {generation, applied revision}
  defp installed do
    case Data.remote_generation(@name, @remote) do
      nil -> nil
      known -> {known, Data.remote_cluster_epoch_revision(@name, @remote)}
    end
  end

  # the newer of two {generation, revision}: a higher generation counter,
  # or the same generation and a higher revision
  defp newest(nil, new), do: new

  defp newest({{c1, _} = g1, r1}, {{c2, _} = g2, r2}) do
    cond do
      c2 > c1 -> {g2, r2}
      c2 == c1 and r2 > r1 -> {g2, r2}
      true -> {g1, r1}
    end
  end

  # Group.Replica.replica_view_current?/2, from the same public reads
  def enabled?(lane) do
    known = Data.remote_generation(@name, @remote)
    observed = Data.remote_cluster_epoch_observed_revision(@name, @remote)

    Data.remote_replica_authority_hint(@name, @remote) == {known, observed} and
      Data.remote_cluster_epoch_revision(@name, @remote) == observed and
      Data.remote_view_generation(@name, lane, @remote) == known and
      Data.remote_view_cluster_epoch_revision(@name, lane, @remote) ==
        Data.remote_cluster_epoch_exact_revision(@name, @remote) and
      Data.remote_view_observed_revision(@name, lane, @remote) == observed
  end

  defp authority_wrong(newest) do
    known = Data.remote_generation(@name, @remote)
    exact = Data.remote_cluster_epoch_exact_revision(@name, @remote)
    applied = Data.remote_cluster_epoch_revision(@name, @remote)
    hint = Data.remote_replica_authority_hint(@name, @remote)
    lanes = Enum.filter([0, 1], &enabled?/1)
    epochs = :ets.tab2list(Data.remote_cluster_epochs_table(@name))

    cond do
      lanes != [] and {known, applied} != newest ->
        {:enabled_behind, lanes, {known, applied}, newest}

      is_integer(exact) and is_integer(applied) and exact > applied ->
        {:exact_above_applied, exact, applied}

      match?({^known, hinted} when is_integer(applied) and applied > hinted, hint) ->
        {:applied_above_hint, applied, hint}

      hint != nil and known == nil ->
        {:hint_without_generation, hint}

      known == nil and (lanes != [] or epochs != []) ->
        {:left_after_retirement, lanes, epochs}

      true ->
        nil
    end
  end

  # finally: no step left Data's rows wrong
  def never_wrong(view) do
    case view.result.c1 do
      {:ok, {:wrong, _op, _what}} -> false
      _other -> true
    end
  end

  def outcome(view), do: view.result.c1
end
