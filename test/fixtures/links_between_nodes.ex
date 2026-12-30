# Links between processes of two nodes, and Process.exit/2 to a process
# of another node (test/step128_links_between_nodes_test.exs).
#
# The same functions run in the model and on real nodes: alice on the
# left, bob on the right; each is given the other.
defmodule Fix.LinksBetweenNodes do
  # (the model's nodes have these names, real nodes do not)
  defp model?, do: node() in [:left, :right, :a, :b, :c]

  # A large message ahead on the connection: what the sender sends next
  # is behind it. On real nodes the sender does not wait for room on the
  # connection, now or later (async_dist: link/1 and unlink/1 wait too).
  defp ahead(to) do
    unless model?(), do: :erlang.process_flag(:async_dist, true)
    send(to, {:ahead, if(model?(), do: 1, else: :binary.copy(<<0>>, 64_000_000))})
  end

  defp trap, do: Process.flag(:trap_exit, true)
  defp exit_of(pid), do: receive(do: ({:EXIT, ^pid, why} -> why))
  defp there(pid), do: receive(do: ({:EXIT, ^pid, why} -> why), after: (0 -> :none))
  defp down(ref), do: receive(do: ({:DOWN, ^ref, :process, _, why} -> why))

  defp asks(bob) do
    send(bob, :ping)
    receive do: (:pong -> :ok)
  end

  defp pongs(alice) do
    receive do: (:ping -> send(alice, :pong))
  end

  # bob's worker: passes :watching on to bob, and ends with `why` when it
  # is told to
  defp worker(why) do
    bob = self()

    spawn_monitor(fn ->
      receive do: (:watching -> send(bob, :watching))
      receive do: (:stop -> exit(why))
    end)
  end

  # A worker whose end its own node hears of some milliseconds before the
  # other node (a reason that is no atom, and 300000 monitors: step 124).
  defp slow_worker do
    bob = self()
    {w, r} = worker({:shutdown, :bye})

    if not model?() do
      spawn(fn ->
        for _ <- 1..300_000, do: Process.monitor(w)
        send(bob, :crowd)
        Process.sleep(:infinity)
      end)

      receive do: (:crowd -> :ok)
    end

    {w, r}
  end

  defp live, do: receive(do: ({:live, pid} -> pid))

  defp linked do
    pid = live()
    true = Process.link(pid)
    send(pid, :watching)
    pid
  end

  # ---- unlink/1 against the exit signal

  # alice has heard from bob that the worker is gone, and takes the link
  # away: the exit signal was first, or there is none any more
  def unlinks_late(bob) do
    trap()
    pid = linked()
    receive do: (:over -> :ok)
    true = Process.unlink(pid)
    before = there(pid)
    asks(bob)
    {before, there(pid)}
  end

  # ... the exit signal is there when she does (she has waited for it)
  def unlinks_after(bob) do
    trap()
    pid = linked()
    receive do: (:over -> :ok)
    why = exit_of(pid)
    true = Process.unlink(pid)
    asks(bob)
    {why, there(pid)}
  end

  def tells(alice) do
    {w, r} = slow_worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    _ = down(r)
    send(alice, :over)
    pongs(alice)
    :told
  end

  # alice takes the link away and then tells the worker to end: nothing
  def unlinks_first(bob) do
    trap()
    pid = linked()
    true = Process.unlink(pid)
    send(pid, :stop)
    receive do: (:over -> :ok)
    asks(bob)
    there(pid)
  end

  def hears_end(alice) do
    {w, r} = worker(:shutdown)
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    :shutdown = down(r)
    send(alice, :over)
    pongs(alice)
    :told
  end

  # ---- what is on its way to the other end when the link between the
  # nodes goes

  # unlink/1: bob still has his half
  def unlinks_cuts(bob) do
    trap()
    true = Process.link(bob)
    asks(bob)
    ahead(bob)
    true = Process.unlink(bob)
    true = Node.disconnect(node(bob))
    mine = there(bob)
    send(bob, :over)
    asks(bob)
    {mine, there(bob)}
  end

  # link/1: bob never hears of it
  def links_cuts(bob) do
    trap()
    asks(bob)
    ahead(bob)
    true = Process.link(bob)
    true = Node.disconnect(node(bob))
    why = exit_of(bob)
    send(bob, :over)
    asks(bob)
    why
  end

  # ... with a monitor of him between the two
  def links_watches_cuts(bob) do
    trap()
    asks(bob)
    ahead(bob)
    true = Process.link(bob)
    ref = Process.monitor(bob)
    true = Node.disconnect(node(bob))
    why = exit_of(bob)
    :noconnection = down(ref)
    send(bob, :over)
    asks(bob)
    why
  end

  def hears(alice) do
    trap()
    pongs(alice)
    receive do: (:over -> :ok)
    pongs(alice)
    there(alice)
  end

  # the link goes, and alice unlinks, or links again, at once
  def cut_unlinks(bob) do
    trap()
    true = Process.link(bob)
    asks(bob)
    true = Node.disconnect(node(bob))
    true = Process.unlink(bob)
    first = there(bob)
    send(bob, :over)
    asks(bob)
    {first, there(bob)}
  end

  def cut_links(bob) do
    trap()
    true = Process.link(bob)
    asks(bob)
    true = Node.disconnect(node(bob))
    true = Process.link(bob)
    first = exit_of(bob)
    send(bob, :over)
    asks(bob)
    {first, there(bob)}
  end

  # bob takes the link between the nodes away and tells a process of his
  # own node, which is linked to one of alice's: what does it hear first?
  # (On real nodes a third process of bob's has 200000 links to the other
  # node, so that telling all of them takes some milliseconds.)
  def has_crowd(bob) do
    w = spawn(fn -> receive do: (:never -> :ok) end)
    send(bob, {:live, w})

    unless model?() do
      pids = for _ <- 1..200_000, do: spawn(fn -> receive do: (:never -> :ok) end)
      send(bob, {:crowd, pids})
    end

    receive do: (:done -> :ok)
  end

  def cuts_and_tells(alice) do
    unless model?(), do: crowd(receive(do: ({:crowd, pids} -> pids)))
    w = live()
    me = self()

    {h, r} =
      spawn_monitor(fn ->
        trap()
        true = Process.link(w)
        send(me, :linked)

        first =
          receive do
            :over -> :told
            {:EXIT, ^w, why} -> why
          end

        exit({:shutdown, first})
      end)

    receive do: (:linked -> :ok)
    true = Node.disconnect(node(alice))
    send(h, :over)
    first = down(r)
    send(alice, :done)
    first
  end

  defp crowd(pids) do
    me = self()

    spawn(fn ->
      trap()
      for pid <- pids, do: Process.link(pid)
      send(me, :crowd)
      receive do: (:never -> :ok)
    end)

    receive do: (:crowd -> :ok)
  end

  # no link between the nodes and none is made (auto_connect: false)
  def apart_links(bob) do
    trap()
    true = Node.disconnect(node(bob))
    true = Process.link(bob)
    exit_of(bob)
  end

  def apart_unlinks(bob) do
    trap()
    true = Node.disconnect(node(bob))
    true = Process.link(bob)
    true = Process.unlink(bob)
    there(bob)
  end

  def idles(_alice), do: :idle

  # ---- link/1 is on its way when the worker ends

  def links_late(bob) do
    trap()
    w = live()
    send(bob, :kill_it)
    ahead(bob)
    true = Process.link(w)
    exit_of(w)
  end

  def ends_it(alice) do
    {w, r} = worker(:shutdown)
    send(alice, {:live, w})
    receive do: (:kill_it -> :ok)
    send(w, :watching)
    send(w, :stop)
    :shutdown = down(r)
    :told
  end

  # ---- a link made again while the exit signal of the first is on its
  # way (three nodes: the worker is c's, its news is behind a large
  # message to a, and a is told through b)

  def relinks(_b, _c) do
    trap()
    pid = linked()
    receive do: (:over -> :ok)
    true = Process.unlink(pid)
    before = there(pid)
    true = Process.link(pid)
    {before, exit_of(pid)}
  end

  # Leave the link down until the worker's node has answered the
  # monitor request. Any old link exit still in flight arrives before
  # that DOWN, while there is no link for it to end.
  def relinks_after_down(_b, _c) do
    trap()
    pid = linked()
    receive do: (:over -> :ok)
    true = Process.unlink(pid)
    before = there(pid)
    :noproc = down(Process.monitor(pid))
    true = Process.link(pid)
    {before, exit_of(pid)}
  end

  def passes(a, _c) do
    receive do: (:over -> :ok)
    send(a, :over)
    :passed
  end

  def ends_behind(a, b) do
    {w, r} = worker(:shutdown)
    send(a, {:live, w})
    receive do: (:watching -> :ok)
    ahead(a)
    send(w, :stop)
    :shutdown = down(r)
    send(b, :over)
    :told
  end

  # ---- both ends link, one unlinks and ends

  def helper_both(bob) do
    {h, r} =
      spawn_monitor(fn ->
        receive do: (:go -> :ok)
        true = Process.link(bob)
        true = Process.unlink(bob)
        send(bob, :unlinked)
        exit(:shutdown)
      end)

    send(bob, {:live, h})
    send(h, :go)
    :shutdown = down(r)
    :ended
  end

  def links_too(_alice) do
    trap()
    h = live()
    true = Process.link(h)
    receive do: (:unlinked -> :ok)
    :ok = settled(h)
    there(h)
  end

  # (until h is gone and what its node had to say has come)
  defp settled(h) do
    ref = Process.monitor(h)
    _ = down(ref)
    :ok
  end

  # both link, both unlink, alice links again and her process ends
  def helper_again(bob) do
    {_h, r} =
      spawn_monitor(fn ->
        true = Process.link(bob)
        send(bob, {:live, self()})
        receive do: (:go -> :ok)
        true = Process.unlink(bob)
        true = Process.link(bob)
        exit(:shutdown)
      end)

    :shutdown = down(r)
    :ended
  end

  def unlinks_too(_alice) do
    trap()
    h = live()
    true = Process.link(h)
    send(h, :go)
    true = Process.unlink(h)
    :ok = settled(h)
    there(h)
  end

  # ---- whether the process traps exits is asked when the signal arrives

  # a helper of alice that is given the worker
  defp helper(fun) do
    {h, r} = spawn_monitor(fn -> fun.(live()) end)
    send(h, {:live, live()})
    {h, r}
  end

  def traps_late(_bob) do
    {h, r} =
      helper(fn pid ->
        true = Process.link(pid)
        send(pid, :watching)
        receive do: (:over -> :ok)
        trap()
        exit({:shutdown, {:message, exit_of(pid)}})
      end)

    receive do: (:over -> send(h, :over))
    down(r)
  end

  def tells_only(alice) do
    {w, r} = slow_worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    _ = down(r)
    send(alice, :over)
    :told
  end

  # ---- the reason :kill of a link is not the untrappable one

  def linked_to_it(_bob) do
    {_h, r} =
      helper(fn pid ->
        true = Process.link(pid)
        send(pid, :watching)
        receive do: (:never -> :ok)
      end)

    down(r)
  end

  def trapping(_bob) do
    trap()
    exit_of(linked())
  end

  def ends_with_kill(alice) do
    {w, r} = worker(:kill)
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    down(r)
  end

  # a worker that is gone already
  def links_dead(_bob) do
    trap()
    w = live()
    true = Process.link(w)
    exit_of(w)
  end

  def helper_dead(_bob) do
    {_h, r} =
      helper(fn pid ->
        true = Process.link(pid)
        receive do: (:never -> :ok)
      end)

    down(r)
  end

  def dead(alice) do
    {w, r} = spawn_monitor(fn -> :ok end)
    :normal = down(r)
    send(alice, {:live, w})
    :told
  end

  # ---- Process.exit/2 to a process of another node

  # bob's process that runs `fun`, known to alice
  defp runs(alice, fun) do
    {w, r} = spawn_monitor(fun)
    send(alice, {:live, w})
    {w, r}
  end

  # the signal has its place among the messages of its sender
  def exits_between(_bob) do
    w = live()
    receive do: (:go -> :ok)
    send(w, :one)
    true = Process.exit(w, :boom)
    send(w, :two)
    :sent
  end

  def takes_three(alice) do
    me = self()

    {_w, r} =
      runs(alice, fn ->
        trap()
        send(me, :traps)
        exit({:shutdown, for(_ <- 1..3, do: receive(do: (m -> short(m, alice))))})
      end)

    receive do: (:traps -> send(alice, :go))
    down(r)
  end

  defp short({:EXIT, pid, why}, pid), do: {:exit, why}
  defp short(m, _), do: m

  # ... also against a message to a name of that node: the process that
  # has the name ends before the message arrives
  def exits_then_name(bob) do
    w = live()
    receive do: (:named -> :ok)
    true = Process.exit(w, :shutdown)
    send({:box, node(bob)}, :hello)
    :sent
  end

  def has_box(alice) do
    {w, r} =
      runs(alice, fn -> receive do: (:hello -> exit({:shutdown, :got})) end)

    true = Process.register(w, :box)
    send(alice, :named)
    why = down(r)
    pongs(alice)
    why
  end

  def exits_then_name_asks(bob) do
    :sent = exits_then_name(bob)
    asks(bob)
  end

  # the reasons: what becomes of a process that traps exits, or not
  def exits(_bob) do
    w = live()
    why = receive(do: ({:why, why} -> why))
    true = Process.exit(w, why)
    send(w, :stop)
    :sent
  end

  def traps_kill(alice), do: reason(alice, true, :kill)
  def traps_normal(alice), do: reason(alice, true, :normal)
  def not_normal(alice), do: reason(alice, false, :normal)
  def not_shutdown(alice), do: reason(alice, false, :shutdown)

  defp reason(alice, traps, why) do
    me = self()

    {_w, r} =
      runs(alice, fn ->
        if traps, do: trap()
        send(me, :ready)

        receive do
          {:EXIT, ^alice, why} -> exit({:shutdown, {:message, why}})
          :stop -> exit({:shutdown, :lives})
        end
      end)

    receive do: (:ready -> :ok)
    send(alice, {:why, why})
    down(r)
  end

  # lost with the link between the nodes
  def exits_cuts(bob) do
    w = live()
    asks(bob)
    ahead(bob)
    true = Process.exit(w, :shutdown)
    true = Node.disconnect(node(bob))
    send(bob, :over)
    :cut
  end

  def stops_after(alice) do
    {w, r} = runs(alice, fn -> receive do: (:stop -> exit({:shutdown, :lives})) end)
    pongs(alice)
    receive do: (:over -> :ok)
    send(w, :stop)
    down(r)
  end

  # to a process that is gone, and with no link that can be made
  def exits_dead(bob) do
    w = live()
    true = Process.exit(w, :kill)
    asks(bob)
    :sent
  end

  def dead_pongs(alice) do
    :told = dead(alice)
    pongs(alice)
    :told
  end

  def exits_apart(bob) do
    w = live()
    true = Node.disconnect(node(bob))
    true = Process.exit(w, :shutdown)
    true = Node.connect(node(bob))
    send(w, :stop)
    :sent
  end

  def stopped(alice) do
    {_w, r} = runs(alice, fn -> receive do: (:stop -> exit({:shutdown, :lives})) end)
    down(r)
  end

  # the last act of a process: ahead of the DOWN of its death
  def helper_exits(bob) do
    {h, r} =
      spawn_monitor(fn ->
        receive do: (:watched -> :ok)
        true = Process.exit(bob, :boom)
      end)

    send(bob, {:live, h})
    down(r)
  end

  def hears_both(_alice) do
    trap()
    h = live()
    ref = Process.monitor(h)
    send(h, :watched)

    receive do
      {:EXIT, ^h, :boom} -> {:exit, down(ref)}
      {:DOWN, ^ref, _, _, why} -> {:down, why, there(h)}
    end
  end

  # a link, and the kill: the other end is told killed
  def kills_linked(_bob) do
    {_h, r} =
      helper(fn pid ->
        true = Process.link(pid)
        true = Process.exit(pid, :kill)
        receive do: (:never -> :ok)
      end)

    down(r)
  end

  # a signal of a to a process of c is on its way while another process
  # of c ends (three nodes; carol is told through b)
  def exits_late(b, c) do
    receive do: (:traps -> :ok)
    ahead(c)
    true = Process.exit(c, :boom)
    send(b, :over)
    :sent
  end

  def passes_on(_a, c) do
    receive do: (:over -> :ok)
    send(c, :over)
    :passed
  end

  def hears_death(a, _b) do
    trap()
    send(a, :traps)
    receive do: (:over -> :ok)
    {_, r} = spawn_monitor(fn -> :ok end)
    :normal = down(r)
    if there(a) == :none, do: {:later, exit_of(a)}, else: :there
  end

  # ---- the node of the other end stops

  # alice is linked to one worker and monitors another, and stops their node
  def stops_linked(bob) do
    trap()
    w1 = linked()
    w2 = live()
    ref = Process.monitor(w2)
    asks(bob)
    :ok = GlaPlus.Node.stop(node(bob))
    {exit_of(w1), down(ref)}
  end

  def two_workers(alice) do
    {w1, _} = worker(:shutdown)
    {w2, _} = worker(:shutdown)
    send(alice, {:live, w1})
    receive do: (:watching -> :ok)
    send(alice, {:live, w2})
    pongs(alice)
    receive do: (:never -> :ok)
  end

  # ... when she has heard that the worker is gone
  def stops_told(bob) do
    trap()
    w = linked()
    receive do: (:over -> :ok)
    :ok = GlaPlus.Node.stop(node(bob))
    exit_of(w)
  end

  def tells_waits(alice) do
    :told = tells_only(alice)
    receive do: (:never -> :ok)
  end

  # ... while the two of them end one another: alice's own helper, linked
  # to the worker, does not trap exits
  def stops_kills(bob) do
    {_h, r} =
      helper(fn pid ->
        true = Process.link(pid)
        send(pid, :watching)
        receive do: (:never -> :ok)
      end)

    receive do: (:watched -> :ok)
    :ok = GlaPlus.Node.stop(node(bob))
    down(r)
  end

  def watched_worker(alice) do
    {w, r} = worker(:shutdown)
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(alice, :watched)
    send(w, :stop)
    _ = down(r)
    receive do: (:never -> :ok)
  end

  # (an alias of bob's: not modelled)
  def exits_alias(_bob) do
    a = receive(do: ({:alias, a} -> a))
    Process.exit(a, :shutdown)
  end

  def gives_alias(alice), do: send(alice, {:alias, Process.alias()})

  # ---- node_steps: :together, with uses of a table around a link and the
  # signal it brings
  def works_linked(_bob) do
    {_h, r} =
      helper(fn pid ->
        :ets.new(:out, [:named_table, :public])
        :ets.insert(:out, {:n, 1})
        true = Process.link(pid)
        send(pid, :stop)
        :ets.insert(:out, {:n, 2})
        :ets.insert(:out, {:n, 3})
        [{:n, n}] = :ets.lookup(:out, :n)
        exit({:shutdown, n})
      end)

    down(r)
  end

  def ends_when_told(alice) do
    me = self()

    # (it traps exits: alice's helper can end first)
    {w, r} =
      spawn_monitor(fn ->
        trap()
        send(me, :traps)
        receive do: (:stop -> exit(:shutdown))
      end)

    receive do: (:traps -> send(alice, {:live, w}))
    down(r)
  end

  # ---- node_steps: :together, with uses of a table around the signal of
  # Process.exit/2

  def works_exits(_bob) do
    :ets.new(:out, [:named_table, :public])
    w = live()
    :ets.insert(:out, {:n, 1})
    :ets.insert(:out, {:n, 2})
    true = Process.exit(w, :shutdown)
    :ets.insert(:out, {:n, 3})
    [{:n, n}] = :ets.lookup(:out, :n)
    n
  end

  def works_until(alice) do
    {_w, r} =
      runs(alice, fn ->
        :ets.new(:jug, [:named_table, :public])
        :ets.insert(:jug, {:n, 1})
        :ets.insert(:jug, {:n, 2})
        [{:n, n}] = :ets.lookup(:jug, :n)
        exit({:shutdown, n})
      end)

    down(r)
  end
end
