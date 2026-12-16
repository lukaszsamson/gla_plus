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
end
