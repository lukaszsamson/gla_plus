# Joins and leaves between the two messages with which two scopes of :pg
# meet (step 220). Alice's scope is there first and alice watches. Bob's
# scope starts, some processes join, and it asks hers. She sends her members
# and asks back. What bob's node does between those two messages is told to
# her scope one by one, and the answer with all his members comes after it.
#
# On real nodes the moment is held by `between/2`: bob's scope takes the
# genuine `discover` of hers out of its mailbox and is given it again when
# his processes have joined and left. The model has no such step and explores
# every order of the messages.
#
# A process is named by its place in the list that bob sends.
defmodule Fix.PgMeet do
  defp model?, do: node() in [:left, :right, :a, :b, :c]
  defp hold, do: if(not model?(), do: :ok = :sys.suspend(:team, :infinity), else: :ok)
  defp go_on, do: if(not model?(), do: :ok = :sys.resume(:team, :infinity), else: :ok)

  defp start, do: {:ok, _} = :pg.start_link(:team)
  defp idle, do: spawn(fn -> receive do: (:never -> :ok) end)
  defp places(members, pids), do: Enum.map(members, &place(&1, pids, 0))
  defp place(_, [], _), do: :mine
  defp place(pid, [pid | _], n), do: n
  defp place(pid, [_ | rest], n), do: place(pid, rest, n + 1)

  defp join(group, pids), do: :ok = :pg.join(:team, group, pids)
  defp leave(group, pids), do: :ok = :pg.leave(:team, group, pids)

  # ---- alice

  # {what the monitor of :red was told, the members of :red}, when all that
  # bob's scope sent has been handled (`ends/2`). If her scope ends instead,
  # {:badkey, group} takes the place of the members.
  def watch(bob) do
    start()
    watched(bob)
  end

  # with a member of her own in :red
  def watch_with_mine(bob) do
    start()
    join(:red, self())
    watched(bob)
  end

  # ... and the groups there are
  def watch_groups(bob) do
    start()
    {told, members} = watched(bob)
    {told, members, if(is_list(members), do: groups(), else: [])}
  end

  defp groups, do: Enum.sort(:pg.which_groups(:team) -- [:done, :back, :over])

  # the snapshots of monitors that come later
  def watch_again(bob) do
    start()
    {told, _} = watched(bob)
    {_, all} = :pg.monitor_scope(:team)
    {told, length(all.red)}
  end

  defp watched(bob) do
    Process.flag(:trap_exit, true)
    {ref, _} = :pg.monitor(:team, :red)
    refs = subscribes()
    pids = meets(bob)

    case all_heard(refs, bob) do
      :ok ->
        {told(ref, pids), places(:pg.get_members(:team, :red), pids)}

      {:badkey, _} = ended ->
        send(bob, :ended)
        {told(ref, pids), ended}
    end
  end

  # Bob joins :done, she joins :back when she has heard of that, and he joins
  # :over when he has heard of her. A scope hears of a join by itself behind
  # the two messages, so his has answered hers before :over, whatever was
  # between the two.
  # (she subscribes before the scopes meet: hers may have ended after it)
  defp subscribes do
    {done, []} = :pg.monitor(:team, :done)
    {over, []} = :pg.monitor(:team, :over)
    {done, over}
  end

  defp all_heard({done, over}, bob) do
    with :ok <- heard(done, bob) do
      join(:back, self())
      heard(over, bob)
    end
  end

  defp heard(ref, pid) do
    receive do
      {^ref, :join, _, [^pid]} -> :ok
      {:EXIT, _, {{:badkey, group}, _}} -> {:badkey, group}
    end
  end

  defp over(alice) do
    join(:done, self())
    {ref, members} = :pg.monitor(:team, :back)

    if alice in members do
      join(:over, self())
    else
      receive do
        {^ref, :join, :back, [^alice]} -> join(:over, self())
        # (her scope has)
        :ended -> :ok
      end
    end
  end

  # all groups, by a monitor of the scope
  def watch_scope(bob) do
    start()
    {ref, %{}} = :pg.monitor_scope(:team)
    pids = meets(bob)
    all_told(ref, bob, pids)
  end

  defp all_told(ref, bob, pids) do
    receive do
      {^ref, :join, :over, [^bob]} ->
        []

      {^ref, :join, :done, [^bob]} ->
        join(:back, self())
        receive do: ({^ref, :join, :back, _} -> all_told(ref, bob, pids))

      {^ref, what, group, who} ->
        [{what, group, places(who, pids)} | all_told(ref, bob, pids)]
    end
  end

  # (hers is held until his first processes have joined)
  defp meets(bob) do
    hold()
    send(bob, :go)
    pids = receive do: ({:joined, pids} -> pids)
    go_on()
    pids
  end

  defp told(ref, pids) do
    receive do
      {^ref, what, :red, who} -> [{what, places(who, pids)} | told(ref, pids)]
    after
      0 -> []
    end
  end

  # no monitor: the first members she sees
  def read(bob) do
    start()
    pids = meets(bob)
    first = members()
    send(bob, :read)
    places(first, pids)
  end

  # ... and what she has of :red when she sees somebody in :blue
  def read_other(bob) do
    start()
    _ = meets(bob)
    wait_blue()
    n = length(:pg.get_members(:team, :red))
    send(bob, :read)
    n
  end

  defp wait_blue, do: if(:pg.get_members(:team, :blue) == [], do: wait_blue(), else: :ok)

  defp members do
    case :pg.get_members(:team, :red) do
      [] -> members()
      some -> some
    end
  end

  def first_is_first(bob) do
    start()
    {ref, []} = :pg.monitor(:team, :red)
    pids = meets(bob)
    receive do: ({^ref, :join, :red, who} -> 0 in places(who, pids))
  end

  # the end of the link, or of bob's scope, tells her of all that leave
  def cut(bob), do: gone(bob, fn -> Node.disconnect(node(bob)) end)
  def stopped(bob), do: gone(bob, fn -> send(bob, :stop) end)

  defp gone(bob, go) do
    start()
    {ref, []} = :pg.monitor(:team, :red)
    refs = subscribes()
    pids = meets(bob)
    :ok = all_heard(refs, bob)
    joined = told(ref, pids)
    go.()
    receive do: ({^ref, :leave, :red, who} -> {joined, places(who, pids)})
  end

  # ---- bob: his scope, `before`, and `meanwhile` between the two messages

  # (and `last`: `over/1`, or nothing where alice does not wait for him)
  defp bob(alice, n, before, meanwhile, last \\ &over/1) do
    receive do: (:go -> :ok)
    start()
    pids = for _ <- 1..n, do: idle()
    before.(pids)
    held = between(alice, pids)
    meanwhile.(pids)
    release(held)
    last.(alice)
  end

  # (the question of alice's scope: there can be others)
  defp between(alice, pids) do
    left = node(alice)

    if model?() do
      send(alice, {:joined, pids})
      :none
    else
      hold()
      send(alice, {:joined, pids})
      me = self()

      :sys.replace_state(
        :team,
        fn state ->
          receive do
            question when elem(question, 0) == :discover and node(elem(question, 1)) == left ->
              send(me, {:held, question})
          end

          state
        end,
        :infinity
      )

      go_on()
      # (what is before it in the mailbox has been handled)
      _ = :sys.get_state(:team, :infinity)
      receive do: ({:held, question} -> question)
    end
  end

  defp release(held) do
    unless model?() do
      send(:team, held)
      _ = :sys.get_state(:team, :infinity)
    end

    :ok
  end

  defp first([a | _]), do: join(:red, a)

  def join_one(alice), do: bob(alice, 2, &first/1, fn [_, b] -> join(:red, b) end)

  def join_list(alice), do: bob(alice, 3, &first/1, fn [_, b, c] -> join(:red, [b, c]) end)

  def join_two(alice) do
    bob(alice, 3, &first/1, fn [_, b, c] ->
      join(:red, b)
      join(:red, c)
    end)
  end

  def join_other(alice), do: bob(alice, 2, &first/1, fn [_, b] -> join(:blue, b) end)

  def join_both_groups(alice) do
    bob(
      alice,
      2,
      fn [a, _] ->
        join(:red, a)
        join(:blue, a)
      end,
      fn [_, b] -> join(:red, b) end
    )
  end

  def leave_one(alice), do: bob(alice, 1, &first/1, fn [a] -> leave(:red, a) end)

  def dies(alice) do
    bob(alice, 1, &first/1, fn [a] ->
      send(a, :never)
      gone_here(a)
    end)
  end

  # until his scope has heard of the death
  defp gone_here(pid) do
    if :pg.get_members(:team, :red) == [pid], do: gone_here(pid), else: :ok
  end

  def leave_and_join(alice) do
    bob(alice, 1, &first/1, fn [a] ->
      leave(:red, a)
      join(:red, a)
    end)
  end

  def join_and_leave_first(alice) do
    bob(alice, 2, &first/1, fn [a, b] ->
      join(:red, b)
      leave(:red, a)
    end)
  end

  def join_and_leave_it(alice) do
    bob(alice, 2, &first/1, fn [_, b] ->
      join(:red, b)
      leave(:red, b)
    end)
  end

  def join_untold(alice),
    do: bob(alice, 2, &first/1, fn [_, b] -> join(:red, b) end, fn _ -> :ok end)

  # (held until alice has read)
  def join_unread(alice), do: unread(alice, :red)
  def join_other_unread(alice), do: unread(alice, :blue)

  defp unread(alice, group) do
    meanwhile = fn [_, b] ->
      join(group, b)
      receive(do: (:read -> :ok))
    end

    bob(alice, 2, &first/1, meanwhile, fn _ -> :ok end)
  end

  def join_and_stop(alice) do
    :ok = join_one(alice)
    receive do: (:stop -> :ok)
    scope = Process.whereis(:team)
    Process.unlink(scope)
    Process.exit(scope, :kill)
    :ok
  end

  # Alice has a member in :here, and he joins again when he has heard of
  # her answer: her scope has asked his back by then, and gets his answer
  # first. So nothing can come before the first one.
  def join_known(alice) do
    receive do: (:go -> :ok)
    start()
    pids = [a, b] = [idle(), idle()]
    join(:red, a)
    send(alice, {:joined, pids})
    hears(:back, alice)
    join(:red, b)
    join(:done, self())
  end

  def watch_and_join(bob) do
    start()
    {ref, []} = :pg.monitor(:team, :red)
    {done, []} = :pg.monitor(:team, :done)
    pids = meets(bob)
    {:ok, first} = receive do: ({^ref, :join, :red, who} -> {:ok, places(who, pids)})
    join(:back, self())
    receive do: ({^done, :join, :done, [^bob]} -> :ok)
    {first, told(ref, pids)}
  end

  defp hears(group, pid) do
    {ref, members} = :pg.monitor(:team, group)
    if pid not in members, do: receive(do: ({^ref, :join, ^group, [^pid]} -> :ok))
    :pg.demonitor(:team, ref)
  end

  # ---- several that leave together

  def leave_list(alice) do
    receive do: (:go -> :ok)
    start()
    pids = [a, b, c] = [idle(), idle(), idle()]
    join(:red, [b, c])
    send(alice, {:joined, pids})
    receive do: (:leave -> :ok)
    # (one of them is no member)
    leave(:red, [c, a, b])
    over(alice)
  end

  def watch_leave(bob) do
    start()
    {ref, []} = :pg.monitor(:team, :red)
    refs = subscribes()
    pids = meets(bob)
    receive do: ({^ref, :join, :red, [_, _]} -> :ok)
    send(bob, :leave)
    :ok = all_heard(refs, bob)
    told(ref, pids)
  end

  def two_groups(alice) do
    receive do: (:go -> :ok)
    start()
    pids = [a, b] = [idle(), idle()]
    join(:red, [a, b])
    join(:blue, b)
    join(:done, self())
    send(alice, {:joined, pids})
    :ok
  end

  def scope_cut(bob) do
    start()
    {ref, %{}} = :pg.monitor_scope(:team)
    pids = meets(bob)
    joined = for _ <- 1..3, do: receive(do: ({^ref, :join, g, who} -> {g, places(who, pids)}))
    Node.disconnect(node(bob))
    left = for _ <- 1..3, do: receive(do: ({^ref, :leave, g, who} -> {g, places(who, pids)}))
    # (the order of the groups is that of a map)
    {Enum.sort(joined) == Enum.sort(left), Enum.sort(left) |> Keyword.delete(:done)}
  end

  # ---- scopes that meet again

  # his scope starts again, with another member
  def watch_restart(bob) do
    start()
    {ref, []} = :pg.monitor(:team, :red)
    pids = meets(bob)
    first = news(ref, pids)
    join(:here, self())
    second = news(ref, pids)
    [first, second, news(ref, pids)]
  end

  def restarts(alice) do
    receive do: (:go -> :ok)
    start()
    pids = [a, b] = [idle(), idle()]
    join(:red, a)
    send(alice, {:joined, pids})
    hears(:here, alice)
    scope = Process.whereis(:team)
    ref = Process.monitor(scope)
    Process.unlink(scope)
    Process.exit(scope, :kill)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    start()
    join(:red, b)
  end

  # the link goes and comes back, and both have joined meanwhile
  def watch_relink(bob) do
    start()
    {ref, []} = :pg.monitor(:team, :red)
    pids = meets(bob)
    first = news(ref, pids)
    join(:blue, self())
    receive do: (:heard -> :ok)
    Node.disconnect(node(bob))
    join(:green, self())
    second = news(ref, pids)
    [first, second, news(ref, pids)]
  end

  def relinks(alice) do
    receive do: (:go -> :ok)
    start()
    pids = [a, b] = [idle(), idle()]
    join(:red, a)
    {ref, []} = :pg.monitor(:team, :blue)
    {green, []} = :pg.monitor(:team, :green)
    send(alice, {:joined, pids})
    receive do: ({^ref, :join, :blue, [^alice]} -> send(alice, :heard))
    receive do: ({^ref, :leave, :blue, [^alice]} -> :ok)
    join(:red, b)
    true = Node.connect(node(alice))
    receive do: ({^ref, :join, :blue, [^alice]} -> :ok)
    receive do: ({^green, :join, :green, [^alice]} -> :ok)
  end

  defp news(ref, pids), do: receive(do: ({^ref, what, :red, who} -> {what, places(who, pids)}))

  # ---- three nodes: the question of alice's scope is held, carol's is not

  def third_alice(bob, _carol), do: watch(bob)

  def third_bob(alice, carol) do
    receive do: (:go -> :ok)
    receive do: (:carol_watches -> :ok)
    start()
    pids = [a, b] = [idle(), idle()]
    join(:red, a)
    held = between(alice, pids)
    # (his scope knows carol's, and she has been told of the first)
    hears(:carol, carol)
    join(:red, b)
    release(held)
    send(carol, {:joined, pids})
    over(alice)
  end

  def third_carol(_alice, bob) do
    start()
    join(:carol, self())
    {ref, []} = :pg.monitor(:team, :red)
    {_, over} = subscribes()
    send(bob, :carol_watches)
    pids = receive do: ({:joined, pids} -> pids)
    :ok = heard(over, bob)
    told(ref, pids)
  end
end
