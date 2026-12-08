# Step 111, items 3 and 4 (test/step111_group_laws_test.exs): a shard of
# the UNMODIFIED Group.Replica killed and started again, with
# Group.Replica.Data as a process of its own that owns the tables (step
# 109's Fix.GroupDataServer and Fix.GroupProcShard).
defmodule Fix.GroupAckShard do
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Data, Fix.GroupProcShard]}

  # Fix.GroupProcShard, and asked who owns each of `keys` here
  def init(args), do: Fix.GroupProcShard.init(args)

  def handle_info({:fix_ask, from, {:owners, keys} = what}, state) do
    owners =
      for key <- keys do
        case Data.registry_lookup(:g, 0, nil, key) do
          nil -> {key, nil}
          entry -> {key, elem(entry, 0)}
        end
      end

    send(from, {:fix_answer, what, owners})
    {:noreply, state}
  end

  def handle_info(message, state), do: Fix.GroupProcShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}
end

defmodule Fix.GroupAckCrash do
  alias Group.Replica
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Replica, Data]}
  @shard :g_replica_0

  # A client: `steps` in order; the answers of the steps that have one.
  # `time` is what `System.system_time/0` is in a shard it starts; `peer`
  # the shard 0 of the other node (or nil); `killer` a process that is
  # told :now (or nil).
  #
  #   {:register, key}  the request `Group.register/3` sends shard 0 of
  #       this node, for this process: `{:register, key, answer}`, the
  #       answer `{:exit, reason}` when the shard ended first
  #   :watch     monitors shard 0 of this node
  #   :now       tells the killer that it may kill
  #   :kill      kills shard 0 of this node
  #   :restart   waits until the shard that is watched has ended and
  #              starts one, as the supervisor of the shards does (the
  #              tables are Data's and stay)
  #   {:owners, keys}   who owns each key on this node (pids), and on the
  #              peer's node: `{:owners, here, there}` (there is nil
  #              without a peer)
  #   :quiet, {:sleep, ms}
  def client(time, peer, killer, steps) do
    Process.put(:fix, {time, peer, killer})
    Enum.flat_map(steps, &step/1)
  end

  defp step({:register, key}) do
    answer =
      try do
        Replica.local_request(
          @shard,
          {:register, nil, Data.generation(:g), key, self(), %{}},
          :infinity
        )
      catch
        :exit, reason -> {:exit, reason}
      end

    [{:register, key, answer}]
  end

  defp step(:watch) do
    Process.put(:watched, Process.monitor(Process.whereis(@shard)))
    []
  end

  defp step(:now) do
    {_time, _peer, killer} = Process.get(:fix)
    send(killer, :now)
    []
  end

  defp step(:kill) do
    Process.exit(Process.whereis(@shard), :kill)
    []
  end

  defp step(:restart) do
    ref = Process.get(:watched)
    receive do: ({:DOWN, ^ref, :process, _pid, _reason} -> :ok)
    {time, _peer, _killer} = Process.get(:fix)
    {:ok, _pid} = GenServer.start(Fix.GroupAckShard, {time, Process.whereis(:g_data)})
    []
  end

  defp step({:owners, keys}) do
    {_time, peer, _killer} = Process.get(:fix)
    here = ask(@shard, {:owners, keys})
    there = if peer, do: ask({@shard, node(peer)}, {:owners, keys})
    [{:owners, here, there}]
  end

  defp step(:quiet) do
    Process.sleep(1_000)
    []
  end

  defp step({:sleep, ms}) do
    Process.sleep(ms)
    []
  end

  defp ask(shard, what) do
    send(shard, {:fix_ask, self(), what})
    receive do: ({:fix_answer, ^what, answer} -> answer)
  end

  # Kills shard 0 of its node, once, at any moment after a client's :now.
  def killer do
    receive do: (:now -> :ok)
    Process.exit(Process.whereis(@shard), :kill)
    :killed
  end
end

defmodule Fix.GroupAckCrashProps do
  # For `GlaPlus.Laws.live_owner_kept/4`: the registrations a client was
  # answered :ok to, `{key, client}`.
  def acked(view) do
    for name <- [:cl, :lcl, :rcl],
        {:ok, answers} <- [Map.get(view.result, name)],
        {:register, key, :ok} <- answers,
        do: {key, name}
  end

  # ... and who owns `key` at the end, as the reader's last answer has it:
  # `:here` on the reader's node, `:there` on the other one.
  def owner(view, {reader, where}, key) do
    case Map.get(view.result, reader) do
      {:ok, answers} ->
        case List.last(answers) do
          {:owners, here, _there} when where == :here -> find(here, key)
          {:owners, _here, there} when there != nil -> find(there, key)
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp find([], _key), do: nil
  defp find([{key, pid} | _rest], key), do: pid
  defp find([_other | rest], key), do: find(rest, key)

  # every client came to its end (a law that reads what they answered
  # says nothing of a run in which one did not)
  def ended(view) do
    Enum.all?([:cl, :lcl, :rcl], fn name ->
      case Map.get(view.result, name) do
        nil -> not Map.has_key?(view.pids, name)
        {:ok, _answers} -> true
        _ -> false
      end
    end)
  end

  # what the clients answered, the pids as names
  def answers(view) do
    for name <- [:cl, :lcl, :rcl], Map.has_key?(view.pids, name) do
      {name, named(view, Map.get(view.result, name))}
    end
  end

  defp named(view, {:ok, answers}), do: {:ok, Enum.map(answers, &answer(view, &1))}
  defp named(_view, other), do: other

  defp answer(view, {:owners, here, there}),
    do: {:owners, pairs(view, here), if(there, do: pairs(view, there))}

  defp answer(_view, {:register, key, {:exit, _reason}}), do: {:register, key, :exit}
  defp answer(_view, other), do: other

  defp pairs(view, list), do: for({key, pid} <- list, do: {key, name(view, pid)})

  defp name(_view, nil), do: nil

  defp name(view, pid) do
    case for({name, ^pid} <- Map.to_list(view.pids), do: name) do
      [name | _] -> name
      [] -> :other
    end
  end
end
