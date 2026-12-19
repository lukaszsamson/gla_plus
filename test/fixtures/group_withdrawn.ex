# Step 125, item 1: a registration that was taken back while two nodes
# were apart, and the repair of the other node by the journal or by a
# snapshot (test/step125_group_repair_paths_test.exs). The shards are
# step 98's, the snapshot code the code's own as in steps 97 and 111
# (Fix.GroupRestartSnapshot), and two functions of Group.Replica.Data are
# the original with a count.
defmodule Fix.GroupWithdrawn do
  alias Group.Replica
  alias Group.Replica.Data

  @compile {:no_warn_undefined,
            [
              Replica,
              Data,
              Fix.GroupRun,
              Fix.GroupShard,
              Fix.GroupThree,
              Fix.GroupWithdrawnShard,
              Fix.GroupRepairPaths,
              Fix.GroupRestartSnapshot
            ]}
  @shard :g_replica_0

  ## how a shard was repaired, counted in its process dictionary

  # data.ex:999, called by `apply_replica_delta_run/5` only
  # (replica.ex:4735), in the line before it applies records of the
  # peer's journal.
  def ensure_replica_cursor(name, shard, stream_id) do
    Process.put(:fix_journal_applied, Process.get(:fix_journal_applied, 0) + 1)
    :ets.insert_new(Data.replica_cursor_table(name, shard), {stream_id, 0})
    :ok
  end

  def counted, do: {Process.get(:fix_snapshots, 0), Process.get(:fix_journal_applied, 0)}

  # `Group.get_config/1`
  def config_2(_name), do: Map.put(Fix.GroupShard.config(), :replicated_oplog_max_entries, 2)
  def config_65536(_name), do: Fix.GroupShard.config()

  # What is replaced beside step 98's stubs. (The count of the snapshots
  # is step 111's, in `Data.begin_replica_snapshot_install/4`.)
  def stubs(max_entries) do
    %{
      {Data, :ensure_replica_cursor, 3} => {__MODULE__, :ensure_replica_cursor},
      {Data, :begin_replica_snapshot_install, 4} =>
        {Fix.GroupRepairPaths, :begin_replica_snapshot_install},
      {:erlang, :spawn, 1} => {Fix.GroupRestartSnapshot, :spawn_inline},
      {Group, :get_config, 1} => {__MODULE__, :"config_#{max_entries}"}
    }
  end

  ## clients

  # `steps` of Fix.GroupWithdrawnSteps; `a` and `b` are the two clients
  def client(a, b, steps) do
    Enum.flat_map(steps, fn
      {:start, time} ->
        {:ok, _pid} = GenServer.start(Fix.GroupWithdrawnShard, time)
        []

      # (`spawn/3`: `spawn/1` is the worker of a snapshot here)
      :other ->
        pid = spawn(__MODULE__, :other, [self()])
        receive do: ({:other, ^pid, answers} -> answers)

      :paths ->
        shard = Process.whereis(@shard)
        send(shard, {:fix_paths, self()})
        receive do: ({:fix_paths, ^shard, counts} -> [counts])

      step ->
        Fix.GroupThree.client({a, b, nil}, [step])
    end)
  end

  def other(client) do
    shard = Process.whereis(@shard)
    generation = Fix.GroupRun.generation(shard)

    joined =
      Replica.local_request(shard, {:join, nil, generation, "other", self(), %{}}, :infinity)

    left = Replica.local_request(shard, {:leave, nil, generation, "other", self()}, :infinity)
    send(client, {:other, self(), [joined, left]})
  end
end

# A Fix.GroupTwoShard that can also be asked how it was repaired.
defmodule Fix.GroupWithdrawnShard do
  @compile {:no_warn_undefined, [Fix.GroupTwoShard, Fix.GroupWithdrawn]}

  def init(time), do: Fix.GroupTwoShard.init(time)

  def handle_info({:fix_paths, from}, state) do
    send(from, {:fix_paths, self(), Fix.GroupWithdrawn.counted()})
    {:noreply, state}
  end

  def handle_info(message, state), do: Fix.GroupTwoShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}
end

defmodule Fix.GroupWithdrawnProps do
  # what the two clients answered: {a, b}
  def answers(view), do: {Map.get(view.result, :acl), Map.get(view.result, :bcl)}

  # Each client registers once, so the node identifies the registration.
  # Compare claims and owners on both nodes, leaving out repair counters.
  def registrations(view) do
    {{:ok, [:ok | a]}, {:ok, [:ok, :ok | b]}} = answers(view)
    {registration(a), registration(b)}
  end

  defp registration(answers) do
    {_members, owner} = Enum.at(answers, -2)
    {Enum.at(answers, -3), owner}
  end

  def withdrawn(view) do
    case answers(view) do
      {_, {:ok, [:ok, :ok | _]}} -> [:b]
      _ -> []
    end
  end

  def present(view) do
    {{a, left}, {b, right}} = registrations(view)
    a ++ b ++ [left, right]
  end

  ## The law, the same for every scenario (`GlaPlus.Laws.live_owner_kept/4`
  ## with these two): who registered "k", was answered :ok and did not
  ## give it up has it at the end, on both nodes. The clients are alive
  ## to the end, so when one of two has given its registration up, the
  ## other keeps "k". Nothing in it is about how a node is repaired.

  def held(view) do
    {a, b} = answers(view)
    held(:acl, a) ++ held(:bcl, b)
  end

  # (a never unregisters; b's second answer is that of its unregister)
  defp held(:acl, {:ok, [:ok | _rest]}), do: [{"k", :acl}]
  defp held(:bcl, {:ok, [:ok, unregistered | _rest]}) when unregistered != :ok, do: [{"k", :bcl}]
  defp held(_client, _answers), do: []

  # who has "k" on the node of a client, as it read it last
  def owner(view, client, _key) do
    case Map.get(view.result, client) do
      {:ok, answers} ->
        case Enum.at(answers, -2) do
          {_members, :a} -> :acl
          {_members, :b} -> :bcl
          {_members, other} -> other
        end

      _ ->
        nil
    end
  end

  ## For `cover_finally:`, how a was repaired

  def a_by_the_journal(view), do: match?({0, runs} when runs > 0, a_paths(view))
  def a_by_a_snapshot(view), do: match?({installed, 0} when installed > 0, a_paths(view))

  defp a_paths(view) do
    case Map.get(view.result, :acl) do
      {:ok, answers} -> List.last(answers)
      _ -> nil
    end
  end

  ## What each scenario ends with, in the model and on real nodes

  def expected(name) do
    # (b applies a's journal: the registration, and its end when a has
    # lost the key)
    other = if name == :journal, do: [], else: [:ok, :ok]
    b = [:ok, :ok] ++ other ++ [:no_signal]

    case name do
      :snapshot ->
        a_has_it = [[:a], {[], :a}]
        {{:ok, [:ok, :no_signal] ++ a_has_it ++ [{1, 0}]}, {:ok, b ++ a_has_it ++ [{0, 1}]}}

      _ ->
        free = [[], {[], nil}]

        {{:ok, [:ok, {:signal, {:group_registry_conflict, "k", %{}}}] ++ free ++ [{0, 1}]},
         {:ok, b ++ free ++ [{0, 2}]}}
    end
  end
end
