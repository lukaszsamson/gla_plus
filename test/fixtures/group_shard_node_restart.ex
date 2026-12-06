# Shards of the UNMODIFIED Group.Replica (phoenixframework/group,
# 054b6cc), one on each node, where the shard of the node that goes on
# is started again (step 97's) while the other node is stopped and
# started (step 101's): test/step102_group_shard_node_restart_test.exs.
defmodule Fix.GroupShardNodeRestart do
  @compile {:no_warn_undefined, [Fix.GroupShardNodeRestartShard, Fix.GroupNodeRestart]}
  @shard :g_replica_0

  # The client of Fix.GroupNodeRestart.client/3 with:
  #
  #   {:start, time, counter}   the tables of the shard have an heir,
  #       this client (as the tables of a real shard that ends are still
  #       `Group.Replica.Data`'s)
  #   :lose_shard    the shard of this node is killed, and is gone: what
  #       it is sent from now is lost
  #   :shard_again   a shard is started that is given the tables and then
  #       does `Group.Replica.init/1`, as the shard a supervisor starts
  #       again does (step 97's :again)
  #
  # On a real node a shard is never gone, its supervisor starts another
  # at once: there the shard is suspended where this one is killed, and
  # killed where this one is started (Fix.GroupNodeRestartPeer). What it
  # is sent between the two is lost in both.
  def client(me, clients, steps), do: Enum.flat_map(steps, &step(&1, me, clients))

  defp step({:start, time, counter}, _me, _clients) do
    {:ok, _pid} = GenServer.start(Fix.GroupShardNodeRestartShard, {time, counter, self()})
    []
  end

  defp step(:lose_shard, _me, _clients) do
    pid = Process.whereis(@shard)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    receive do: ({:DOWN, ^ref, :process, ^pid, _reason} -> [])
  end

  defp step(:shard_again, _me, _clients) do
    tables = Fix.GroupRestartShard.tables()

    Enum.each(tables, fn table ->
      receive do: ({:"ETS-TRANSFER", ^table, _from, _data} -> :ok)
    end)

    # (the time of a's shard is 1)
    {:ok, pid} = GenServer.start(Fix.GroupShardNodeRestartShard, {:again, 1})
    Enum.each(tables, &:ets.give_away(&1, pid, nil))
    send(pid, :fix_go)
    # (it has done init/1 when it answers)
    send(pid, {:fix_ask, self(), :generation})
    receive do: ({:fix_answer, :generation, _generation} -> [])
  end

  # One turn of the shard's anti-entropy timer, taken now, with the
  # shard's clock (`System.monotonic_time/1`) at `ms`.
  defp step({:turn, ms}, _me, _clients) do
    send(Process.whereis(@shard), {:fix_turn, self(), ms})
    receive do: (:fix_turned -> [])
  end

  defp step(step, me, clients), do: Fix.GroupNodeRestart.client(me, clients, [step])

  # `System.monotonic_time/1` in a shard: 0, or what a `{:turn, ms}`
  # step last said
  def monotonic_time(_unit), do: Process.get(:group_monotonic, 0)
end

# A Fix.GroupNodeRestartShard whose tables have an heir, and one that is
# given the tables of another.
defmodule Fix.GroupShardNodeRestartShard do
  @compile {:no_warn_undefined, [Group.Replica, Fix.GroupRestartShard, Fix.GroupNodeRestartShard]}

  def init({:again, time}), do: Fix.GroupRestartShard.init({:again, time, 0})

  def init({time, counter, heir}),
    do: Fix.GroupRestartShard.init({time, counter, 0, heir})

  # the anti-entropy turn the timer would start (the timer is held)
  def handle_info({:fix_turn, from, ms}, state) do
    Process.put(:group_monotonic, ms)

    {:noreply, state} =
      Group.Replica.handle_info({:group_replica_anti_entropy, state.anti_entropy_ref}, state)

    send(from, :fix_turned)
    {:noreply, state}
  end

  def handle_info(message, state), do: Fix.GroupNodeRestartShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}
end

# What the clients answered, `{a, b, b2}` (Fix.GroupNodeRestartProps).
defmodule Fix.GroupShardNodeRestartProps do
  @compile {:no_warn_undefined, [Fix.GroupNodeRestartProps]}

  def answers(view), do: Fix.GroupNodeRestartProps.answers(view)

  defp has(members, owner),
    do: {members, length(members), owner, if(owner, do: [owner], else: [])}

  # a's steps: the join; what a has with b there; after b has stopped
  # and a's shard was started again: what a has, its peers, whether it
  # has a generation of b; and the same three 500 ms after the link.
  # b2's: the join, the registration, the signal, what b2 has and its
  # peers 600 ms after the link.

  # The shard that was lost had been told `nodedown`: nothing of the old
  # b is in the tables the new shard finds. With the link both have a's
  # member and b2's, and "k" is b2's.
  def expected(:shard_told) do
    {{:ok,
      [:ok, has([:a, :b], :b), has([:a], nil), [], false] ++
        [has([:a, :b2], :b2), [:b], true]}, {:ok, [:ok, :ok]},
     {:ok, [:ok, :ok, :no_signal, has([:a, :b2], :b2), [:a]]}}
  end

  # No shard of a was told: the new shard finds the member, the
  # registration and the generation of the old b, and keeps them. After
  # the link it still names the process of the node that is gone as a
  # member and as the owner of "k", has no peer and has the old
  # generation; b2 has its own member and registration only, though it
  # has a's shard as its peer.
  def expected(:shard_not_told) do
    {{:ok,
      [:ok, has([:a, :b], :b), has([:a, :b], :b), [], true] ++
        [has([:a, :b], :b), [], true]}, {:ok, [:ok, :ok]},
     {:ok, [:ok, :ok, :no_signal, has([:b2], :b2), [:a]]}}
  end

  # ... and when the lease of the old b has ended on a (a turn of a's
  # anti-entropy timer with the clock 16 s on, then one of each
  # shard's): both have a's member and b2's, "k" is b2's, each has the
  # other as its peer. The last three of a's answers and the last two
  # of b2's are read after those turns.
  def expected(:shard_not_told_lease) do
    {{:ok, a}, b, {:ok, b2}} = expected(:shard_not_told)

    {{:ok, a ++ [has([:a, :b2], :b2), [:b], true]}, b,
     {:ok, b2 ++ [:no_signal, has([:a, :b2], :b2), [:a]]}}
  end

  # ... and when the generation of the node that has started again has a
  # greater integer than the old one, the new shard's hello is taken:
  # as when the shard was told.
  def expected(:shard_not_told_newer) do
    {{:ok,
      [:ok, has([:a, :b], :b), has([:a, :b], :b), [], true] ++
        [has([:a, :b2], :b2), [:b], true]}, {:ok, [:ok, :ok]},
     {:ok, [:ok, :ok, :no_signal, has([:a, :b2], :b2), [:a]]}}
  end

  for name <- [:shard_told, :shard_not_told, :shard_not_told_newer, :shard_not_told_lease] do
    def unquote(name)(view), do: answers(view) == expected(unquote(name))
  end
end
