# In what order the members of a group come from another node (step 219).
# A member is named by its place in the list that bob sends: 0 is the
# process that was started first, so it has the lowest pid. The moment is
# held with `:sys.suspend/2` on real nodes; the model has no such step and
# explores every order of the messages.
defmodule Fix.PgOrder do
  defp model?, do: node() in [:left, :right, :a, :b, :c]
  defp hold, do: if(not model?(), do: :ok = :sys.suspend(:team, :infinity), else: :ok)
  defp go_on, do: if(not model?(), do: :ok = :sys.resume(:team, :infinity), else: :ok)
  # until the scope has handled what is in its mailbox
  defp settled, do: if(not model?(), do: _ = :sys.get_state(:team, :infinity), else: :ok)

  defp start, do: {:ok, _} = :pg.start_link(:team)
  defp idle, do: spawn(fn -> receive do: (:never -> :ok) end)
  defp places(members, pids), do: Enum.map(members, &place(&1, pids, 0))
  defp place(pid, [pid | _], n), do: n
  defp place(pid, [_ | rest], n), do: place(pid, rest, n + 1)

  # Waits until `pid` is in `group`. The call to the scope comes after the
  # whole update that the scope was told of it with.
  defp hears(group, pid) do
    {ref, members} = :pg.monitor(:team, group)
    if pid not in members, do: receive(do: ({^ref, :join, ^group, [^pid]} -> :ok))
    :pg.demonitor(:team, ref)
  end

  # ---- alice's scope starts when all have joined

  def reads(bob) do
    receive do: ({:joined, pids} -> late(bob, pids, fn -> :pg.get_members(:team, :red) end))
  end

  def snapshot(bob) do
    receive do: ({:joined, pids} -> late(bob, pids, fn -> elem(:pg.monitor(:team, :red), 1) end))
  end

  def scope_snapshot(bob) do
    receive do
      {:joined, pids} -> late(bob, pids, fn -> elem(:pg.monitor_scope(:team), 1).red end)
    end
  end

  def reads_twice(bob) do
    receive do: ({:joined, pids} -> late(bob, pids, &:pg.get_members(:team, &1), [:red, :red]))
  end

  def reads_groups(bob) do
    receive do: ({:joined, pids} -> late(bob, pids, &:pg.get_members(:team, &1), [:red, :blue]))
  end

  defp late(bob, pids, read, groups), do: late(bob, pids, fn -> Enum.map(groups, read) end)

  defp late(bob, pids, read) do
    start()
    hears(:here, bob)

    case read.() do
      [members | _] = both when is_list(members) -> Enum.map(both, &places(&1, pids))
      members -> places(members, pids)
    end
  end

  # what a law says that takes the order of the joins for granted
  def first_is_first(bob) do
    receive do
      {:joined, pids} -> late(bob, pids, fn -> :pg.get_members(:team, :red) end) == [0, 1]
    end
  end

  defp joined(alice, pids) do
    :ok = :pg.join(:team, :here, self())
    send(alice, {:joined, pids})
    :pg.get_local_members(:team, :red) |> places(pids)
  end

  def one(alice) do
    start()
    a = idle()
    :ok = :pg.join(:team, :red, a)
    joined(alice, [a])
  end

  def one_call(alice) do
    start()
    [a, b] = pids = [idle(), idle()]
    :ok = :pg.join(:team, :red, [a, b])
    joined(alice, pids)
  end

  # (each join is put in front: this is [0, 1] on bob's node)
  def two_calls(alice) do
    start()
    [a, b] = pids = [idle(), idle()]
    :ok = :pg.join(:team, :red, b)
    :ok = :pg.join(:team, :red, a)
    joined(alice, pids)
  end

  # each process joins itself
  def each_itself(alice) do
    start()
    me = self()

    other =
      spawn(fn ->
        :ok = :pg.join(:team, :red, self())
        send(me, :in)
        receive do: (:never -> :ok)
      end)

    receive do: (:in -> :ok)
    :ok = :pg.join(:team, :red, me)
    joined(alice, [me, other])
  end

  def again(alice) do
    start()
    [a, b] = pids = [idle(), idle()]
    :ok = :pg.join(:team, :red, [a, b])
    :ok = :pg.leave(:team, :red, a)
    :ok = :pg.join(:team, :red, a)
    joined(alice, pids)
  end

  def three(alice) do
    start()
    [a, b, c] = pids = [idle(), idle(), idle()]
    :ok = :pg.join(:team, :red, [b, c, a])
    joined(alice, pids)
  end

  def two_groups(alice) do
    start()
    [a, b] = pids = [idle(), idle()]
    :ok = :pg.join(:team, :red, [a, b])
    :ok = :pg.join(:team, :blue, [b, a])
    joined(alice, pids)
  end

  # (a second join by one process is not modelled: real nodes only)
  def twice(alice) do
    start()
    [a, b] = pids = [idle(), idle()]
    for pid <- [a, b, a], do: :ok = :pg.join(:team, :red, pid)
    joined(alice, pids)
  end

  # 40 processes: a map with more than 32 keys is not in their order
  def many(alice) do
    start()
    pids = for _ <- 1..40, do: idle()
    :ok = :pg.join(:team, :red, pids)
    joined(alice, pids)
  end

  # ---- the scopes know each other when they join

  def reads_after(bob) do
    pids = receive do: ({:joined, pids} -> pids)
    start()
    hears(:here, bob)
    :ok = :pg.join(:team, :back, self())
    hears(:done, bob)
    places(:pg.get_members(:team, :red), pids)
  end

  def joins_after(alice) do
    start()
    [a, b] = pids = [idle(), idle()]
    :ok = :pg.join(:team, :here, self())
    send(alice, {:joined, pids})
    hears(:back, alice)
    :ok = :pg.join(:team, :red, [a, b])
    :ok = :pg.join(:team, :done, self())
    :ok
  end

  # (Real nodes only: in the model a second answer can come after any join.)
  # The link is made again and both scopes hear of that: each asks the
  # other, and asks once more when it is asked. The two processes join
  # between the two answers that bob's scope gives. It sends the join to
  # alice's scope as it is, and all its members in the second answer.
  def reads_before_and_after(bob) do
    start()
    :ok = :pg.join(:team, :here, self())
    hears(:here, bob)
    receive do: (:ready -> :ok)
    relink(node(bob))
    settled()
    hold()
    send(bob, :linked)
    pids = receive do: ({:joined, pids} -> pids)
    go_on()
    hears(:first, bob)
    first = :pg.get_members(:team, :red)
    send(bob, :read)
    hears(:done, bob)
    {places(first, pids), places(:pg.get_members(:team, :red), pids)}
  end

  def joins_between(alice) do
    start()
    :ok = :pg.join(:team, :here, self())
    hears(:here, alice)
    hold()
    send(alice, :ready)
    receive do: (:linked -> :ok)
    unless model?(), do: await_discover(Process.whereis(:team))
    go_on()
    settled()
    [a, b] = pids = [idle(), idle()]
    :ok = :pg.join(:team, :red, [a, b])
    :ok = :pg.join(:team, :first, self())
    hold()
    send(alice, {:joined, pids})
    receive do: (:read -> :ok)
    go_on()
    :ok = :pg.join(:team, :done, self())
  end

  defp relink(node) do
    unless model?() do
      true = Node.disconnect(node)
      true = Node.connect(node)
    end
  end

  # (the scopes have met: any `discover` is one of the new link)
  defp await_discover(scope) do
    {:messages, news} = Process.info(scope, :messages)
    up = Enum.find_index(news, &match?({:nodeup, _}, &1))

    unless up && Enum.any?(news, &(is_tuple(&1) and elem(&1, 0) == :discover)) do
      Process.sleep(1)
      await_discover(scope)
    end
  end

  # ---- three nodes: two that are told of bob's processes, one after the
  # other

  def third_reads(bob, _carol) do
    receive do: ({:joined, pids} -> late(bob, pids, fn -> :pg.get_members(:team, :red) end))
  end

  def third_carol(alice, bob) do
    pids = receive do: ({:joined, pids} -> pids)
    seen = late(bob, pids, fn -> :pg.get_members(:team, :red) end)
    send(alice, {:joined, pids})
    seen
  end

  def third_bob(_alice, carol), do: one_call(carol)

  # ---- alice has subscribed when the news of the members comes

  def told(bob) do
    pids = receive do: ({:joined, pids} -> pids)
    start()
    {ref, members} = :pg.monitor(:team, :red)
    send(bob, :subscribed)

    if members == [],
      do: {:told, messages(ref, length(pids), [], pids)},
      else: {:found, places(members, pids)}
  end

  # the members named by each message, until as many as `n` have joined
  defp messages(ref, n, got, pids) do
    if length(Enum.concat(got)) < n do
      receive do: ({^ref, :join, :red, members} -> messages(ref, n, [members | got], pids))
    else
      Enum.map(Enum.reverse(got), &places(&1, pids))
    end
  end

  def one_call_held(alice), do: held(alice, fn [a, b] -> :pg.join(:team, :red, [a, b]) end)

  def two_calls_held(alice) do
    held(alice, fn [a, b] ->
      :ok = :pg.join(:team, :red, b)
      :pg.join(:team, :red, a)
    end)
  end

  defp held(alice, join) do
    start()
    pids = [idle(), idle()]
    :ok = join.(pids)
    hold()
    send(alice, {:joined, pids})
    receive do: (:subscribed -> :ok)
    go_on()
  end

  # Both scopes run and bob's has not heard of alice's when the two join,
  # each in a call of its own. (Hers is held: it answers his `discover`
  # when they have joined.)
  def told_waits(bob) do
    start()
    {ref, []} = :pg.monitor(:team, :red)
    hold()
    send(bob, :subscribed)
    pids = receive do: ({:joined, pids} -> pids)
    go_on()
    messages(ref, length(pids), [], pids)
  end

  def joins_unknown(alice) do
    receive do: (:subscribed -> :ok)
    start()
    [a, b] = pids = [idle(), idle()]
    :ok = :pg.join(:team, :red, b)
    :ok = :pg.join(:team, :red, a)
    send(alice, {:joined, pids})
    :ok
  end

  # One joins and leaves again before the scopes have met.
  def joins_and_leaves(alice) do
    receive do: (:subscribed -> :ok)
    start()
    a = idle()
    :ok = :pg.join(:team, :red, a)
    :ok = :pg.leave(:team, :red, a)
    :ok = :pg.join(:team, :here, self())
    send(alice, {:joined, [a]})
    :ok
  end

  def told_nothing(bob) do
    start()
    {ref, []} = :pg.monitor(:team, :red)
    hold()
    send(bob, :subscribed)
    receive do: ({:joined, _} -> :ok)
    go_on()
    hears(:here, bob)

    receive do
      {^ref, action, :red, _} -> action
    after
      0 -> :nothing
    end
  end
end
