defmodule Fix.PgMonitor do
  def local do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :red, self())
    {all, %{red: [me]}} = :pg.monitor_scope(:team)
    {one, [^me]} = :pg.monitor(:team, :red)
    :ok = :pg.leave(:team, :red, me)
    receive do: ({^all, :leave, :red, [^me]} -> :ok)
    receive do: ({^one, :leave, :red, [^me]} -> :ok)
    :ok = :pg.join(:team, :blue, me)
    :ok = :pg.join(:team, :red, me)
    :ok = :pg.demonitor(:team, one)
    receive do: ({^all, :join, :blue, [^me]} -> :ok)
    receive do: ({^all, :join, :red, [^me]} -> :ok)
    :ok = :pg.demonitor(:team, all)

    receive do
      msg -> {:unexpected, msg}
    after
      0 -> {me == self(), :pg.demonitor(:team, one)}
    end
  end

  def watch(bob) do
    {:ok, _} = :pg.start_link(:team)
    {ref, []} = :pg.monitor(:team, :red)
    send(bob, :ready)
    receive do: ({^ref, :join, :red, [^bob]} -> send(bob, :seen))
    receive do: ({^ref, :leave, :red, [^bob]} -> :ok)
  end

  def join(_alice) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:ready -> :ok)
    :ok = :pg.join(:team, :red, self())
    receive do: (:seen -> :ok)
    :ok = :pg.leave(:team, :red, self())
  end

  def member_dies do
    {:ok, _} = :pg.start_link(:team)
    {ref, []} = :pg.monitor(:team, :red)
    member = spawn(fn -> :pg.join(:team, :red, self()) end)
    receive do: ({^ref, :join, :red, [^member]} -> :ok)
    receive do: ({^ref, :leave, :red, [^member]} -> :pg.get_members(:team, :red))
  end

  def duplicate do
    {:ok, _} = :pg.start_link(:team)
    :pg.monitor(:team, :red)
    :pg.monitor(:team, :red)
    :ok
  end

  # reads the group and only then subscribes, without a look at the
  # snapshot: a join between the two is missed
  def watch_late(bob) do
    {:ok, _} = :pg.start_link(:team)
    send(bob, :ready)
    members = :pg.get_members(:team, :red)
    {ref, _} = :pg.monitor(:team, :red)
    if members == [], do: receive(do: ({^ref, :join, :red, [^bob]} -> :ok)), else: :ok
  end

  def join_once(_alice) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:ready -> :ok)
    :pg.join(:team, :red, self())
  end

  # Two processes in one call. The scope sends one message with both, and
  # what is in it depends on whether bob's scope knew alice's when he
  # joined: `known` and `late` below hold one case each.
  def watch_two(bob) do
    {:ok, _} = :pg.start_link(:team)
    {ref, []} = :pg.monitor(:team, :red)
    send(bob, :ready)
    receive do: ({^ref, :join, :red, pids} -> {length(pids), hd(pids) == bob})
  end

  def join_two(_alice) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:ready -> :ok)
    join_red_twice()
  end

  defp join_red_twice do
    other = spawn(fn -> receive do: (:never -> :ok) end)
    :pg.join(:team, :red, [self(), other])
  end

  # Bob joins when his scope has told him that alice is in :here, so it
  # knows her scope: it sends her scope the join, with the list as it is.
  def watch_two_known(bob) do
    {:ok, _} = :pg.start_link(:team)
    {ref, []} = :pg.monitor(:team, :red)
    :ok = :pg.join(:team, :here, self())
    receive do: ({^ref, :join, :red, pids} -> {length(pids), hd(pids) == bob})
  end

  def join_two_known(alice) do
    {:ok, _} = :pg.start_link(:team)

    case :pg.monitor(:team, :here) do
      {_, [^alice]} -> :ok
      {ref, []} -> receive do: ({^ref, :join, :here, [^alice]} -> :ok)
    end

    join_red_twice()
  end

  # For real nodes only (`:sys` on the scope). Bob has joined before
  # alice's scope starts, and his is held until she has subscribed: it
  # answers her scope's `discover` with all its members then.
  def watch_two_late(bob) do
    receive do: (:joined -> :ok)
    {:ok, _} = :pg.start_link(:team)
    {ref, []} = :pg.monitor(:team, :red)
    send(bob, :subscribed)
    receive do: ({^ref, :join, :red, pids} -> {length(pids), hd(pids) == bob})
  end

  def join_two_late(alice) do
    {:ok, _} = :pg.start_link(:team)
    :ok = join_red_twice()
    :ok = :sys.suspend(:team, :infinity)
    send(alice, :joined)
    receive do: (:subscribed -> :ok)
    :sys.resume(:team, :infinity)
  end

  # bob is in two groups, and one of them is watched
  def join_both(alice) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:ready -> :ok)
    :ok = :pg.join(:team, :blue, self())
    :ok = :pg.join(:team, :red, self())
    send(alice, :joined)
  end

  def watch_cut(bob), do: watch_gone(bob, fn -> Node.disconnect(node(bob)) end)
  def watch_stop(bob), do: watch_gone(bob, fn -> GlaPlus.Node.stop(node(bob)) end)

  defp watch_gone(bob, go) do
    {:ok, _} = :pg.start_link(:team)
    {ref, []} = :pg.monitor(:team, :red)
    send(bob, :ready)
    receive do: ({^ref, :join, :red, [^bob]} -> :ok)
    # (nothing of bob's is left to be sent, which would make the link again)
    receive do: (:joined -> :ok)
    go.()
    receive do: ({^ref, :leave, :red, [^bob]} -> :pg.get_members(:team, :red))
  end

  def scope_cut(bob) do
    {:ok, _} = :pg.start_link(:team)
    {ref, _} = :pg.monitor_scope(:team)
    send(bob, :ready)
    receive do: ({^ref, :join, :blue, [^bob]} -> :ok)
    receive do: ({^ref, :join, :red, [^bob]} -> :ok)
    Node.disconnect(node(bob))
    receive do: ({^ref, :leave, group, [^bob]} -> group)
  end

  # the scope starts when bob is in both groups already, and is told of
  # them in one message
  def watch_found(bob) do
    send(bob, :ready)
    receive do: (:joined -> :ok)
    {:ok, _} = :pg.start_link(:team)

    case :pg.monitor(:team, :red) do
      {_, [^bob]} -> :snapshot
      {ref, []} -> receive do: ({^ref, :join, :red, [^bob]} -> :told)
    end
  end
end
