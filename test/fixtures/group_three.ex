# Three shards of the UNMODIFIED Group.Replica (phoenixframework/group,
# 054b6cc), one on each node of a three-node scenario
# (test/step98_group_three_nodes_test.exs). The shards are step 94's
# (Fix.GroupTwoShard, test/fixtures/group_two.ex), and so is what is
# replaced (Fix.GroupTwo.stubs/0).
defmodule Fix.GroupThree do
  alias Group.Replica
  @compile {:no_warn_undefined, [Replica, Fix.GroupRun, Fix.GroupThreeShard]}
  @shard :g_replica_0

  # A client on a node: `steps` in order; the answers of the steps that
  # have one, in order. `clients` are the three clients, in the order of
  # the nodes (a, b, c).
  #
  # A client asks the shard of its own node only, also for what is
  # read: a message to another node's shard would make a link that is
  # not there (or be lost with `auto_connect: false`).
  #
  #   {:start, time}   the shard of this node is started (a
  #       Fix.GroupThreeShard; `System.system_time/0` is `time` in it).
  #       The clients start them one after the other: three shards
  #       that start at the same moment are the product of three
  #       `init/1`, 144 000 states before anything is asked.
  #   {:join, key}, {:leave, key}, {:register, key}, {:unregister, key}
  #       the request Group.join/3 (...) sends its shard, for this process
  #   :read     what the shard of this node has:
  #             {members of "room", owner of "k"}
  #   :claims   whose claims of "k" the shard of this node has
  #   :peers    the nodes this node's shard has a peer shard on
  #   {:sleep, ms}, :quiet (1000 ms)
  #   {:part, node}, {:heal, node}   Node.disconnect/1 and Node.connect/1
  #   :trap     trap exits; :signal  the exit signal that has arrived, if any
  #
  # In what is read a process has the name of its node (:a, :b, :c: the
  # clients).
  def client(clients, steps) do
    Enum.flat_map(steps, &step(&1, clients))
  end

  defp shard, do: Process.whereis(@shard)

  defp node_of(:a, {a, _b, _c}), do: node(a)
  defp node_of(:b, {_a, b, _c}), do: node(b)
  defp node_of(:c, {_a, _b, c}), do: node(c)

  defp step({:start, time}, _clients) do
    {:ok, _pid} = GenServer.start(Fix.GroupThreeShard, time)
    []
  end

  defp step({:join, key}, _clients),
    do: [request({:join, nil, Fix.GroupRun.generation(shard()), key, self(), %{}})]

  defp step({:leave, key}, _clients),
    do: [request({:leave, nil, Fix.GroupRun.generation(shard()), key, self()})]

  defp step({:register, key}, _clients),
    do: [request({:register, nil, Fix.GroupRun.generation(shard()), key, self(), %{}})]

  defp step({:unregister, key}, _clients),
    do: [request({:unregister, nil, Fix.GroupRun.generation(shard()), key})]

  defp step(:read, clients) do
    {members, owner} = Fix.GroupRun.read(shard())
    [{names(members, clients), name(owner, clients)}]
  end

  defp step(:claims, clients) do
    shard = shard()
    send(shard, {:fix_claims, self()})
    receive do: ({:fix_claims, ^shard, pids} -> [names(pids, clients)])
  end

  defp step(:peers, clients) do
    shard = shard()
    send(shard, {:fix_peers, self()})

    receive do
      {:fix_peers, ^shard, nodes} ->
        [for(n <- [:a, :b, :c], node_of(n, clients) in nodes, do: n)]
    end
  end

  defp step(:quiet, _clients) do
    Process.sleep(1_000)
    []
  end

  defp step({:sleep, ms}, _clients) do
    Process.sleep(ms)
    []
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

  # in the order of the names, whatever the order of the pids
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

  defp request(request), do: Replica.local_request(shard(), request, :infinity)
end

# A Fix.GroupTwoShard that can also be asked which nodes it has a peer
# shard on (`remote_shards` of the shard's state).
defmodule Fix.GroupThreeShard do
  @compile {:no_warn_undefined, [Fix.GroupTwoShard]}

  def init(time), do: Fix.GroupTwoShard.init(time)

  def handle_info({:fix_peers, from}, state) do
    send(from, {:fix_peers, self(), Map.keys(state.remote_shards)})
    {:noreply, state}
  end

  def handle_info(message, state), do: Fix.GroupTwoShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}
end

# What the three clients answered: {a, b, c} (:acl, :bcl, :ccl of
# Fix.GroupThree.client/2), each `{:ok, answers}`. A law is the whole of
# it, for every run that ends.
defmodule Fix.GroupThreeProps do
  def answers(view),
    do: {Map.get(view.result, :acl), Map.get(view.result, :bcl), Map.get(view.result, :ccl)}

  defp all(a, b, c), do: {{:ok, a}, {:ok, b}, {:ok, c}}

  # what a shard has when these are the members of "room" and nobody is
  # registered
  defp room(members), do: {members, nil}

  # what the scenario of that name of Fix.GroupThreeSteps ends with
  def expected(:found),
    do: all([[:b, :c], room([])], [[:a, :c], room([])], [[:a, :b], room([])])

  def expected(:join), do: all([:ok, room([:a])], [room([:a])], [room([:a])])

  def expected(:leave),
    do: all([:ok, room([:a]), :ok, room([])], [room([:a]), room([])], [room([:a]), room([])])

  # While a - c is gone a still has b's member, and b and c have both:
  # a link that goes takes what the node at its other end has, and no
  # more.
  def expected(:link_goes) do
    both = room([:b, :c])
    all([room([:b]), both], [:ok, both, both], [:ok, both, both])
  end

  # b alone has its own member only; back with a, b and a have each
  # other's, and neither b has c's nor c has b's (nothing is passed
  # on); back with c, all have all.
  def expected(:cut) do
    every = room([:a, :b, :c])

    all(
      [:ok, room([:a, :c]), every, every],
      [:ok, room([:b]), room([:a, :b]), every],
      [:ok, room([:a, :c]), room([:a, :c]), every]
    )
  end

  # With no a - c link a has its own member, c its own, and b both: b
  # passes nothing on. With the link all have both.
  def expected(:line_join) do
    both = room([:a, :c])
    all([:ok, room([:a]), both], [both, both], [:ok, room([:c]), both])
  end

  # While b - c is gone b still has a's member and not c's; a and c
  # have their own all along.
  def expected(:line_link_goes) do
    a = room([:a])
    c = room([:c])
    all([:ok, a, a], [a, room([:a, :c])], [:ok, c, c])
  end

  # With no a - c link a and c each name themselves and have their own
  # claim only; b has both claims and names c (the later time). Nobody
  # is sent a signal. With the link a is sent the signal, and all name c
  # and have c's claim only.
  def expected(:line_conflict) do
    c = [[:c], {[], :c}]

    all(
      [:ok, :no_signal, [:a], {[], :a}, conflict_signal()] ++ c,
      [[:a, :c], {[], :c}] ++ c,
      [:ok, :no_signal] ++ c ++ [:no_signal] ++ c
    )
  end

  # Registered on three nodes that are apart. With a - b: b (the later
  # time) keeps the key, a is sent the signal. With b - c as well: c
  # keeps it and b is sent the signal; a, which has no link to c, has no
  # claim at all (its own lost to b's, and b took its own back) and
  # names nobody. With a - c: all name c.
  def expected(:apart_conflict) do
    c = [[:c], {[], :c}]

    all(
      [:ok, conflict_signal(), [:b], {[], :b}, :no_signal, [], {[], nil}, :no_signal] ++ c,
      [:ok, conflict_signal()] ++ c ++ [:no_signal] ++ c,
      [:ok, :no_signal] ++ c
    )
  end

  # The same with equal times and the pids in the order c, b, a (a's
  # the greatest): a keeps the key all along and is sent nothing. b is
  # sent the signal with a - b. With b - c as well, b has a's claim and
  # names a, and it does not have c's claim: c has taken it back. (c
  # has no link to a. What c has of b is b's journal: the registration
  # b took back when it lost to a's, and its withdrawal. b's pid is
  # greater than c's. See `:withdrawn`.) At the end c has the signal
  # and all name a.
  def expected(:apart_tie_a) do
    a = [:no_signal, [:a], {[], :a}]

    all(
      [:ok] ++ a ++ a ++ a,
      [:ok, conflict_signal()] ++ tl(a) ++ a,
      [:ok, conflict_signal()] ++ tl(a)
    )
  end

  # a's registration is the earlier one; b's, the later, was taken back
  # by b before the nodes had a link. When they have one, a's client is
  # sent the signal for the registration that is no more, a's claim is
  # gone, and "k" is nobody's on a and on b.
  def expected(:withdrawn) do
    free = [[], {[], nil}]
    all([:ok, conflict_signal()] ++ free, [:ok, :ok, :no_signal] ++ free, [{[], nil}])
  end

  defp conflict_signal, do: {:signal, {:group_registry_conflict, "k", %{}}}

  ## For `GlaPlus.Laws.live_owner_kept/4` (step 107), of `:withdrawn`.

  # What the run saw of who has "k": a's registration was answered :ok,
  # and a's client goes on living. (b's was answered :ok too, and b gave
  # it back: no claim.)
  def a_registered(view) do
    case Map.get(view.result, :acl) do
      {:ok, [:ok | _]} -> [{"k", :acl}]
      _ -> []
    end
  end

  # Who has "k" on the node of a client, as the client read it last (the
  # read names a client by its node).
  def owner_read(view, client, _key) do
    case Map.get(view.result, client) do
      {:ok, answers} ->
        case List.last(answers) do
          {_members, :a} -> :acl
          {_members, :b} -> :bcl
          {_members, :c} -> :ccl
          {_members, other} -> other
          _ -> nil
        end

      _ ->
        nil
    end
  end

  for name <-
        [:found, :join, :leave, :link_goes, :cut, :line_join, :line_link_goes] ++
          [:line_conflict, :apart_conflict, :apart_tie_a, :withdrawn] do
    def unquote(name)(view), do: answers(view) == expected(unquote(name))
  end

  # "k" registered by all three at the same moment, all linked, with
  # the times 1, 2 and 3 on a, b and c. A client was answered :ok, or
  # was refused by a shard that had another's registration already. Of
  # those answered :ok the one with the latest time keeps the key: every
  # shard names it and has its claim and no other; the others answered
  # :ok were sent the signal, and nobody else was.
  def connected_conflict(view) do
    case answers(view) do
      {{:ok, [ra | a]}, {:ok, [rb | b]}, {:ok, [rc | c]}} ->
        registered = for {name, :ok} <- [a: ra, b: rb, c: rc], do: name
        refused = for {name, {:error, :taken}} <- [a: ra, b: rb, c: rc], do: name
        owner = List.last(registered)

        length(registered) + length(refused) == 3 and owner != nil and
          Enum.all?([a: a, b: b, c: c], fn {name, rest} ->
            signal =
              if name in registered and name != owner, do: conflict_signal(), else: :no_signal

            rest == [signal, [owner], {[], owner}]
          end)

      _ ->
        false
    end
  end
end
