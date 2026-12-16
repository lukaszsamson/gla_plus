# For a real node only (never part of a model): the steps of
# Fix.GroupWithdrawnSteps done by a process of a `:peer` node with the
# whole of Group, unmodified, through Group's public functions
# (test/step125_group_repair_paths_test.exs, with GlaPlus.TwoNodes).
#
#   * `GlaPlus.TwoNodes` links the two nodes before it calls these
#     functions, and the scenario begins apart. Each node sets the
#     kernel's `dist_auto_connect` to `never` (as the peers of steps 90
#     and 94 are started with; net_kernel reads it at every attempt to
#     connect), and the link is taken when both have. Group is started
#     after that.
#   * `{:start, _}` starts Group with the scenario's
#     `replicated_oplog_max_entries`, an anti-entropy interval of five
#     minutes and a lease of ten (no turn in a run, as in the model).
#   * a sleep ends at its moment on a clock that starts when the client
#     does, as in Fix.GroupThreePeer.
#   * :paths is a call trace of the two functions of Group.Replica that
#     apply what the other node sent: `commit_snapshot_transfer/5` and
#     `apply_received_replica_records/3`.
defmodule Fix.GroupWithdrawnPeer do
  @compile {:no_warn_undefined, [Group, Group.Replica, Group.Replica.Data, Fix.GroupPeerRun]}
  @name :g

  for name <- Fix.GroupWithdrawnSteps.names() do
    def unquote(:"#{name}_a")(b) do
      {steps, _b_steps} = Fix.GroupWithdrawnSteps.steps(unquote(name))
      apart(:a, b)
      run(steps, {self(), b}, unquote(name))
    end

    def unquote(:"#{name}_b")(a) do
      {_a_steps, steps} = Fix.GroupWithdrawnSteps.steps(unquote(name))
      apart(:b, a)
      run(steps, {a, self()}, unquote(name))
    end
  end

  # Each returns when the nodes have no link and can make none but by
  # `Node.connect/1`: b says that its kernel is told, and a, whose kernel
  # is told before, takes the link.
  defp apart(:a, b) do
    :ok = :application.set_env(:kernel, :dist_auto_connect, :never)
    receive do: (:never -> :ok)
    true = Node.disconnect(node(b))
    still_apart(b)
  end

  defp apart(:b, a) do
    :ok = :application.set_env(:kernel, :dist_auto_connect, :never)
    :ok = :net_kernel.monitor_nodes(true)
    send(a, :never)
    receive do: ({:nodedown, _node} -> :ok)
    :ok = :net_kernel.monitor_nodes(false)
    still_apart(a)
  end

  # (a send does not make the link)
  defp still_apart(other) do
    Process.sleep(300)
    send(other, :not_sent)
    Process.sleep(200)
    [] = Node.list()
  end

  defp run(steps, clients, name) do
    started = System.monotonic_time(:millisecond)

    {answers, _at} =
      Enum.reduce(steps, {[], 0}, fn
        {:sleep, ms}, {answers, at} ->
          Process.sleep(max(started + at + ms - System.monotonic_time(:millisecond), 0))
          {answers, at + ms}

        step, {answers, at} ->
          {answers ++ step(step, clients, name), at}
      end)

    answers
  end

  defp step({:start, _time}, _clients, name) do
    :ok =
      Fix.GroupPeerRun.start(
        replicated_oplog_max_entries: Fix.GroupWithdrawnSteps.max_entries(name),
        replicated_anti_entropy_interval: 300_000,
        replicated_peer_lease_timeout: 600_000
      )

    trace()
    []
  end

  defp step(:trap, _clients, _name) do
    Process.flag(:trap_exit, true)
    []
  end

  defp step({:register, key}, _clients, _name), do: [Group.register(@name, key, %{})]
  defp step({:unregister, key}, _clients, _name), do: [Group.unregister(@name, key)]

  defp step(:other, _clients, _name) do
    client = self()

    pid =
      spawn(fn ->
        answers = [Group.join(@name, "other", %{}), Group.leave(@name, "other")]
        send(client, {:other, self(), answers})
      end)

    receive do: ({:other, ^pid, answers} -> answers)
  end

  defp step({:heal, :b}, {_a, b}, _name) do
    [] = Node.list()
    true = Node.connect(node(b))
    []
  end

  defp step(:signal, _clients, _name) do
    receive do
      {:EXIT, _from, reason} -> [{:signal, reason}]
    after
      0 -> [:no_signal]
    end
  end

  defp step(:claims, clients, _name) do
    claims = Group.Replica.Data.registry_claims(@name, 0, nil, "k")
    [claims |> Enum.map(&who(elem(&1, 0), clients)) |> Enum.sort()]
  end

  defp step(:read, clients, _name) do
    owner =
      case Group.lookup(@name, "k") do
        nil -> nil
        {pid, _meta} -> who(pid, clients)
      end

    [{for({pid, _} <- Group.members(@name, "room"), do: who(pid, clients)), owner}]
  end

  defp step(:paths, _clients, _name) do
    send(:persistent_term.get({__MODULE__, :tracer}), {:seen, self()})
    receive do: ({:seen, counts} -> [counts])
  end

  defp who(pid, {a, b}) do
    cond do
      pid == a -> :a
      pid == b -> :b
      true -> pid
    end
  end

  defp trace do
    tracer = spawn(fn -> seen({0, 0}) end)
    :persistent_term.put({__MODULE__, :tracer}, tracer)
    shard = Process.whereis(Group.Replica.shard_name(@name, 0))

    for {fun, arity} <- [commit_snapshot_transfer: 5, apply_received_replica_records: 3],
        do: 1 = :erlang.trace_pattern({Group.Replica, fun, arity}, true, [:local])

    1 = :erlang.trace(shard, true, [:call, {:tracer, tracer}])
  end

  defp seen({snapshots, runs}) do
    receive do
      {:trace, _pid, :call, {_module, :commit_snapshot_transfer, _args}} ->
        seen({snapshots + 1, runs})

      {:trace, _pid, :call, {_module, :apply_received_replica_records, _args}} ->
        seen({snapshots, runs + 1})

      {:seen, from} ->
        send(from, {:seen, {snapshots, runs}})
        seen({snapshots, runs})
    end
  end
end
