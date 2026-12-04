# For a real node only (never part of a model): the steps of a scenario
# of Fix.GroupThreeSteps done by a process of a `:peer` node with the
# whole of Group, unmodified, through Group's public functions
# (test/step98_group_three_nodes_test.exs, with GlaPlus.ThreeNodes).
#
# Against the model's client (Fix.GroupThree.client/2):
#
#   * `{:start, _}` starts Group (its supervision tree, one shard) with
#     an anti-entropy interval of five minutes and a lease of ten: no turn of
#     anti-entropy and no end of a lease in a run, as in the model. The
#     time of a registration is the node's clock; the clients register
#     in the order a, b, c, so c's is the latest, as with 1, 2 and 3.
#   * a sleep ends at its moment on a clock that starts when the client
#     does (the three are started within milliseconds), so that what the
#     steps before it took does not move it.
#   * what is read is `Group.members/2` and `Group.lookup/2`, and the
#     claims are `Group.Replica.Data.registry_claims/4`.
defmodule Fix.GroupThreePeer do
  @compile {:no_warn_undefined, [Group, Group.Replica, Group.Replica.Data, Fix.GroupPeerRun]}
  @name :g

  for name <- [:connected_conflict | Fix.GroupThreeSteps.names()],
      {side, index} <- [a: 0, b: 1, c: 2] do
    def unquote(:"#{name}_#{side}")(x, y) do
      clients = unquote(side) |> clients(x, y)
      {_links, _auto, steps} = Fix.GroupThreeSteps.steps(unquote(name))
      run(Enum.at(steps, unquote(index)), clients)
    end
  end

  defp clients(:a, b, c), do: {self(), b, c}
  defp clients(:b, a, c), do: {a, self(), c}
  defp clients(:c, a, b), do: {a, b, self()}

  defp run(steps, clients) do
    started = System.monotonic_time(:millisecond)

    {answers, _at} =
      Enum.reduce(steps, {[], 0}, fn step, {answers, at} ->
        case step do
          {:sleep, ms} -> {answers, wait(started, at + ms)}
          :quiet -> {answers, wait(started, at + 1000)}
          _ -> {answers ++ step(step, clients), at}
        end
      end)

    answers
  end

  defp wait(started, at) do
    Process.sleep(max(started + at - System.monotonic_time(:millisecond), 0))
    at
  end

  defp step({:start, _time}, _clients) do
    :ok =
      Fix.GroupPeerRun.start(
        replicated_anti_entropy_interval: 300_000,
        replicated_peer_lease_timeout: 600_000
      )

    []
  end

  defp step({:join, key}, _clients), do: [Group.join(@name, key, %{})]
  defp step({:leave, key}, _clients), do: [Group.leave(@name, key)]
  defp step({:register, key}, _clients), do: [Group.register(@name, key, %{})]
  defp step({:unregister, key}, _clients), do: [Group.unregister(@name, key)]

  defp step(:read, clients) do
    members = Group.members(@name, "room") |> Enum.map(&elem(&1, 0))

    owner =
      case Group.lookup(@name, "k") do
        nil -> nil
        {pid, _meta} -> pid
      end

    [{names(members, clients), name(owner, clients)}]
  end

  defp step(:claims, clients) do
    pids = Group.Replica.Data.registry_claims(@name, 0, nil, "k") |> Enum.map(&elem(&1, 0))
    [names(pids, clients)]
  end

  defp step(:peers, {a, b, c}) do
    shard = Process.whereis(Group.Replica.shard_name(@name, 0))
    nodes = Map.keys(:sys.get_state(shard).remote_shards)
    [for({n, pid} <- [a: a, b: b, c: c], node(pid) in nodes, do: n)]
  end

  defp step({:part, other}, clients) do
    true = Node.disconnect(node_of(other, clients))
    []
  end

  defp step({:heal, other}, clients) do
    true = Node.connect(node_of(other, clients))
    []
  end

  defp step(:trap, _clients) do
    Process.flag(:trap_exit, true)
    []
  end

  defp step(:signal, _clients) do
    receive do
      {:EXIT, _from, reason} -> [{:signal, reason}]
    after
      0 -> [:no_signal]
    end
  end

  defp node_of(:a, {a, _b, _c}), do: node(a)
  defp node_of(:b, {_a, b, _c}), do: node(b)
  defp node_of(:c, {_a, _b, c}), do: node(c)

  defp names(pids, clients), do: pids |> Enum.map(&name(&1, clients)) |> Enum.sort()

  defp name(nil, _clients), do: nil

  defp name(pid, {a, b, c}) do
    cond do
      pid == a -> :a
      pid == b -> :b
      pid == c -> :c
      true -> pid
    end
  end
end
