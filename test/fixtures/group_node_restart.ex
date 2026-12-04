# Shards of the UNMODIFIED Group.Replica (phoenixframework/group,
# 054b6cc), one on each node, where a node stops and starts again under
# its name (test/step101_group_node_restart_test.exs). The shards are
# those of steps 94 and 97 (Fix.GroupShard, Fix.GroupRestartShard), and
# so is what is replaced (Fix.GroupRestart.stubs/0).
defmodule Fix.GroupNodeRestart do
  alias Group.Replica
  @compile {:no_warn_undefined, [Replica, Fix.GroupNodeRestartShard]}
  @shard :g_replica_0

  # A client on a node: `steps` in order; the answers of the steps that
  # have one, in order. `me` is :a, :b or :c, or :b2 for the client of
  # the node b when it has started again. `clients` are the clients the
  # scenario starts with, in the order of the nodes: `{a, b}` or
  # `{a, b, c}`.
  #
  # A client asks the shard of its own node only, also for what is read.
  #
  #   {:start, time, counter}   the shard of this node is started (a
  #       Fix.GroupNodeRestartShard: `System.system_time/0` is `time` in
  #       it, and its generation is `{counter, make_ref()}`)
  #   {:join, key}, {:leave, key}, {:register, key}, {:unregister, key}
  #       the request Group.join/3 (...) sends its shard, for this process
  #   :read     what the shard of this node has: {the members of "room",
  #             the count of "room", the owner of "k", whose claims of "k"}
  #   :peers    the nodes this node's shard has a peer shard on
  #   {:authority, node}   whether this node's shard has a generation of
  #             that node (`Data.remote_generation/2`)
  #   {:sleep, ms}
  #   {:part, node}, {:heal, node}   Node.disconnect/1 and Node.connect/1
  #   {:stop, node}, {:start_node, node}   GlaPlus.Node.stop/1 and start/1
  #   :trap     trap exits; :signal  the exit signal that has arrived, if any
  #   {:hold, ms}   the shard of this node takes no message for that
  #             long (a shard that is busy)
  #   {:helper, {:register, key}}   a process of its own that traps exits
  #             and registers; :helper_answer what it was answered (waits
  #             for it), :helper_signal the exit signal it was sent, if any
  #
  # In what is read a process has a name: :a, :b and :c the clients the
  # scenario starts with, :b2 a process of the node b that is not the
  # first client of b, :a2 a process of the node a that is not a's
  # client.
  def client(me, clients, steps) do
    Enum.flat_map(steps, &step(&1, me, clients))
  end

  defp node_of(:a, clients), do: node(elem(clients, 0))
  defp node_of(:b, clients), do: node(elem(clients, 1))
  defp node_of(:c, clients), do: node(elem(clients, 2))

  defp step({:start, time, counter}, _me, _clients) do
    {:ok, _pid} = GenServer.start(Fix.GroupNodeRestartShard, {time, counter})
    []
  end

  defp step({:join, key}, _me, _clients),
    do: [request({:join, nil, ask(:generation), key, self(), %{}})]

  defp step({:leave, key}, _me, _clients),
    do: [request({:leave, nil, ask(:generation), key, self()})]

  defp step({:register, key}, _me, _clients),
    do: [request({:register, nil, ask(:generation), key, self(), %{}})]

  defp step({:unregister, key}, _me, _clients),
    do: [request({:unregister, nil, ask(:generation), key})]

  defp step(:read, me, clients) do
    {members, owner, count, claims} = ask(:all)
    [{names(members, me, clients), count, name(owner, me, clients), names(claims, me, clients)}]
  end

  defp step(:peers, _me, clients) do
    nodes = ask(:peers)
    all = if tuple_size(clients) == 3, do: [:a, :b, :c], else: [:a, :b]
    [for(n <- all, node_of(n, clients) in nodes, do: n)]
  end

  defp step({:authority, of}, _me, clients), do: [ask({:authority, node_of(of, clients)})]

  defp step({:sleep, ms}, _me, _clients) do
    Process.sleep(ms)
    []
  end

  defp step({:part, other}, _me, clients) do
    true = Node.disconnect(node_of(other, clients))
    []
  end

  defp step({:heal, other}, _me, clients) do
    true = Node.connect(node_of(other, clients))
    []
  end

  defp step({:stop, other}, _me, clients) do
    :ok = GlaPlus.Node.stop(node_of(other, clients))
    []
  end

  defp step({:start_node, other}, _me, clients) do
    :ok = GlaPlus.Node.start(node_of(other, clients))
    []
  end

  defp step({:hold, ms}, _me, _clients) do
    send(Process.whereis(@shard), {:fix_hold, self(), ms})
    receive do: (:fix_held -> [])
  end

  defp step({:helper, {:register, key}}, _me, _clients) do
    client = self()

    spawn(fn ->
      Process.flag(:trap_exit, true)

      send(
        client,
        {:helper_answer, request({:register, nil, ask(:generation), key, self(), %{}})}
      )

      receive do: ({:EXIT, _from, reason} -> send(client, {:helper_signal, reason}))
      receive do: (:never -> :ok)
    end)

    []
  end

  defp step(:helper_answer, _me, _clients) do
    receive do: ({:helper_answer, answer} -> [answer])
  end

  defp step(:helper_signal, _me, _clients) do
    receive do
      {:helper_signal, reason} -> [{:signal, reason}]
    after
      0 -> [:no_signal]
    end
  end

  defp step(:trap, _me, _clients) do
    Process.flag(:trap_exit, true)
    []
  end

  defp step(:signal, _me, _clients) do
    receive do
      {:EXIT, _from, reason} -> [{:signal, reason}]
    after
      0 -> [:no_signal]
    end
  end

  defp ask(what) do
    shard = Process.whereis(@shard)
    send(shard, {:fix_ask, self(), what})
    receive do: ({:fix_answer, ^what, answer} -> answer)
  end

  defp request(request), do: Replica.local_request(Process.whereis(@shard), request, :infinity)

  defp names(pids, me, clients), do: pids |> Enum.map(&name(&1, me, clients)) |> Enum.sort()

  defp name(nil, _me, _clients), do: nil

  defp name(pid, me, clients) do
    cond do
      pid == elem(clients, 0) -> :a
      tuple_size(clients) == 3 and pid == elem(clients, 2) -> :c
      me == :b2 and pid == self() -> :b2
      pid == elem(clients, 1) -> :b
      node(pid) == node(elem(clients, 1)) -> :b2
      node(pid) == node(elem(clients, 0)) -> :a2
      true -> pid
    end
  end
end

# A Fix.GroupRestartShard (test/fixtures/group_restart.ex) started with
# `{time, counter}` (what `System.system_time/0` is in it, and the
# integer of its generation), whose sends are never refused, and that
# can also be asked which nodes it has a peer shard on and whether it
# has a generation of a node.
defmodule Fix.GroupNodeRestartShard do
  @compile {:no_warn_undefined, [Group.Replica.Data, Fix.GroupRestartShard]}

  def init({time, counter}), do: Fix.GroupRestartShard.init({time, counter, 0})

  # nothing is taken for that long: what arrives meanwhile waits
  def handle_info({:fix_hold, from, ms}, state) do
    send(from, :fix_held)
    Process.sleep(ms)
    {:noreply, state}
  end

  def handle_info({:fix_ask, from, :peers}, state) do
    send(from, {:fix_answer, :peers, Map.keys(state.remote_shards)})
    {:noreply, state}
  end

  def handle_info({:fix_ask, from, {:authority, node} = what}, state) do
    send(from, {:fix_answer, what, Group.Replica.Data.remote_generation(:g, node) != nil})
    {:noreply, state}
  end

  def handle_info(message, state), do: Fix.GroupRestartShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}
end

# What the clients answered: `{a, b, b2}` (:acl, :bcl and :bcl2 of
# Fix.GroupNodeRestart.client/3), or `{a, b, c, b2}`. A law is the whole
# of it, for every run that ends. The first client of b has `{:ok,
# answers}` too: it had done its steps when its node was stopped.
defmodule Fix.GroupNodeRestartProps do
  def answers(view) do
    case Map.fetch(view.result, :ccl) do
      {:ok, c} -> {view.result[:acl], view.result[:bcl], c, view.result[:bcl2]}
      :error -> {view.result[:acl], view.result[:bcl], view.result[:bcl2]}
    end
  end

  defp all(a, b, b2), do: {{:ok, a}, {:ok, b}, {:ok, b2}}
  defp unborn(a, b), do: {{:ok, a}, {:ok, b}, {:exit, :"$unborn"}}

  # what a shard has: these members of "room" (and their count), and "k"
  # is `owner`'s, with that claim only
  defp has(members, owner \\ nil),
    do: {members, length(members), owner, if(owner, do: [owner], else: [])}

  # b's member, registration and claim are gone from a with b; a's shard
  # has no peer and no generation of b
  def expected(:stops) do
    unborn([:ok, has([:a, :b], :b), has([:a]), [], false], [:ok, :ok])
  end

  # ... b2 starts with nothing; with the link, a's member is on b2, and
  # nothing of the old b is anywhere; b2's join is on both
  def expected(:again) do
    all(
      [:ok, has([:a, :b], :b), has([:a]), has([:a]), [:b], has([:a, :b2])],
      [:ok, :ok],
      [has([]), has([:a]), [:a], :ok, has([:a, :b2])]
    )
  end

  # a keeps nothing of the old b; b2 registers before the link, and
  # both name it; b2 is sent nothing
  def expected(:registers_again) do
    all(
      [has([], :b), has([]), has([], :b2)],
      [:ok],
      [:ok, :no_signal, has([], :b2)]
    )
  end

  # a's registration, with a time earlier than that of the old b's,
  # stays: a is sent nothing and both name a
  def expected(:registers_on_a) do
    all([has([], :b), :ok, :no_signal, has([], :a)], [:ok], [has([], :a)])
  end

  # While apart a has its own member only and no generation of b, and b
  # its own; after the stop, the start and the link both have a's and
  # b2's.
  def expected(:apart) do
    all(
      [:ok, has([:a, :b]), has([:a]), false, has([:a, :b2])],
      [:ok, has([:b])],
      [:ok, has([:a, :b2])]
    )
  end

  def expected(:apart_registers) do
    all([:ok, :no_signal, has([], :a)], [:ok, has([], :b)], [has([], :a)])
  end

  # no stop: b's member is gone from a while they are apart and back
  # with the link, and a's leave after it is read on b
  def expected(:parted) do
    unborn(
      [:ok, has([:a, :b]), has([:a]), has([:a, :b]), [:b], :ok, has([:b])],
      [:ok, has([:b]), has([:a, :b]), has([:b])]
    )
  end

  # Three nodes, all linked: with b gone a and c have each other's
  # member; b2 has a's with its first link and c's with the second
  # (nothing is passed on); its join is on all three.
  def expected(:three) do
    every = has([:a, :b2, :c])

    {{:ok, [:ok, has([:a, :c]), has([:a, :c]), every]}, {:ok, [:ok, has([:a, :b, :c])]},
     {:ok, [:ok, has([:a, :c]), has([:a, :c]), every]},
     {:ok, [has([:a]), has([:a, :c]), :ok, every]}}
  end

  # With no a - c link: b had both members; with b gone a and c have
  # their own; b2 has both again, and its join is on a and on c.
  def expected(:three_line) do
    {{:ok, [:ok, has([:a]), has([:a, :b2])]}, {:ok, [has([:a, :c])]},
     {:ok, [:ok, has([:c]), has([:b2, :c])]},
     {:ok, [has([:a]), has([:a, :c]), :ok, has([:a, :b2, :c])]}}
  end

  # b2 joins at the moment it makes the link: the join is on a, which
  # has the new shard as its peer and a generation of b again
  def expected(:joins_at_once),
    do: all([has([:b2]), [:b], true], [:ok], [:ok, has([:b2])])

  # a's shard took nothing while b stopped and started: the member of
  # the old b is not on a, whenever it took the frame, and not on b2
  def expected(:held), do: all([:ok, has([:a]), [:b]], [:ok], [has([:a]), [:a]])

  # ... and a registration of the old b, with the later time, that a's
  # shard takes when "k" is registered on a, after it has the news of
  # the node: a's process keeps "k" on both nodes and is sent nothing
  def expected(:held_registers) do
    all([:ok, :ok, :no_signal, has([:a], :a2), [:b]], [:ok], [has([:a], :a2), [:a]])
  end

  for name <-
        [:stops, :again, :registers_again, :registers_on_a, :apart, :apart_registers] ++
          [:parted, :three, :three_line, :joins_at_once, :held, :held_registers] do
    def unquote(name)(view), do: answers(view) == expected(unquote(name))
  end

  # b stopped at any moment of its client's join: the client was
  # answered or it was not, and a has its own member only
  def outcomes(:stops_mid_join) do
    a = {:ok, [:ok, has([:a]), []]}
    [{a, {:ok, [:ok]}, {:exit, :"$unborn"}}, {a, {:exit, :"$nodedown"}, {:exit, :"$unborn"}}]
  end

  # b2 joins at the moment its shard starts, on a node that has its
  # link already: the join is on a at once, or it is not (and comes
  # with the new shard's next anti-entropy turn)
  def outcomes(:joins_before_shard) do
    for a <- [has([]), has([:b2])], do: all([a, [:b], true], [:ok], [:ok, has([:b2])])
  end

  def stops_mid_join(view), do: answers(view) in outcomes(:stops_mid_join)
  def joins_before_shard(view), do: answers(view) in outcomes(:joins_before_shard)

  # the same in less time, read after one anti-entropy turn of each
  # shard: the join is on a
  def joins_before_shard_quick(view),
    do: answers(view) == all([has([:b2]), [:b], true], [:ok], [:ok, has([:b2])])
end
