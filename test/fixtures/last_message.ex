# What is on its way between two nodes when a process ends
# (test/step126_last_message_test.exs).
#
# The same functions run in the model and on real nodes: alice on the
# left, bob on the right; each is given the other. (The last message of
# a process that is lost with the link is last_word / last_cuts of
# test/fixtures/down_on_its_way.ex.)
defmodule Fix.LastMessage do
  defmodule Srv do
    use GenServer
    def init(n), do: {:ok, n}

    # (the request has a large binary on real nodes)
    def handle_call({:add, _junk}, _from, n), do: {:reply, n + 1, n + 1}
  end

  # A server that answers with something large (on real nodes) and ends.
  # There it does not wait for room on the connection (async_dist).
  defmodule Bye do
    use GenServer

    def init(big) do
      if is_binary(big), do: :erlang.process_flag(:async_dist, true)
      {:ok, big}
    end

    def handle_call(:bye, _from, big), do: {:stop, :normal, {:bye, big}, 0}
  end

  # (the model's nodes have these names, real nodes do not)
  defp model?, do: node() in [:left, :right, :a, :b, :c]

  defp junk, do: if(model?(), do: 1, else: :binary.copy(<<0>>, 64_000_000))

  defp down(ref), do: receive(do: ({:DOWN, ^ref, :process, _, why} -> why))

  defp asks(bob) do
    send(bob, :ping)
    receive do: (:pong -> :ok)
  end

  defp pongs(alice) do
    receive do: (:ping -> send(alice, :pong))
  end

  # A worker that passes :watching on to bob and, told to stop, sends its
  # last message (large, and without waiting for room, on real nodes).
  defp last_worker(to) do
    bob = self()
    junk = junk()

    spawn_monitor(fn ->
      receive do: (:watching -> send(bob, :watching))
      receive do: (:stop -> :ok)
      :erlang.send(to, {:last, junk}, [:nosuspend])
    end)
  end

  # A worker whose end its own node hears of some milliseconds before the
  # other node (step 124: a reason that is no atom, and 300000 monitors).
  defp slow_worker do
    bob = self()

    {w, r} =
      spawn_monitor(fn ->
        receive do: (:watching -> send(bob, :watching))
        receive do: (:stop -> exit({:shutdown, :bye}))
      end)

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

  defp watched do
    pid = receive(do: ({:live, pid} -> pid))
    ref = Process.monitor(pid)
    send(pid, :watching)
    {pid, ref}
  end

  # ---- the last message goes to a name: it is ahead of the DOWN

  def boxes(bob) do
    {_pid, ref} = watched()
    true = Process.register(self(), :box)
    why = down(ref)
    first = receive(do: ({:last, _} -> :last), after: (0 -> :none))
    asks(bob)
    {first, why, receive(do: ({:last, _} -> :last), after: (0 -> :none))}
  end

  def last_to_box(alice) do
    {w, r} = last_worker({:box, node(alice)})
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    :normal = down(r)
    pongs(alice)
    :told
  end

  # the same for the noproc of a monitor made when the worker is gone
  def boxes_gone(bob) do
    pid = receive(do: ({:live, pid} -> pid))
    send(pid, :watching)
    receive do: (:over -> :ok)
    true = Process.register(self(), :box)
    why = down(Process.monitor(pid))
    first = receive(do: ({:last, _} -> :last), after: (0 -> :none))
    asks(bob)
    {first, why, receive(do: ({:last, _} -> :last), after: (0 -> :none))}
  end

  def last_to_box_tells(alice) do
    {w, r} = last_worker({:box, node(alice)})
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    :normal = down(r)
    send(alice, :over)
    pongs(alice)
    :told
  end

  # (three processes: one of the left node that does nothing)
  def boxes_gone(bob, _anna), do: boxes_gone(bob)
  def last_to_box_tells(alice, _anna), do: last_to_box_tells(alice)
  def boxes(bob, _anna), do: boxes(bob)
  def last_to_box(alice, _anna), do: last_to_box(alice)
  def idles(_, _), do: :idle

  # (three nodes: the worker is c's, c tells b, b tells a)
  def tells_box(a, b) do
    {w, r} = last_worker({:box, node(a)})
    send(a, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    :normal = down(r)
    send(b, :over)
    :told
  end

  def passes_pongs(a, c) do
    :passed = passes(a, c)
    pongs(a)
    :passed
  end

  # ---- a link to a process that is gone, whose last message is still on
  # its way: the message is ahead of the noproc

  def links_gone(_bob) do
    Process.flag(:trap_exit, true)
    pid = receive(do: ({:live, pid} -> pid))
    receive do: (:over -> :ok)
    true = Process.link(pid)
    why = receive(do: ({:EXIT, ^pid, why} -> why))
    {receive(do: ({:last, _} -> :last), after: (0 -> :none)), why}
  end

  # c has the worker, whose last message goes to a; c tells b, b tells a
  def links_gone(_bob, _carol), do: links_gone(nil)

  def passes(a, _c) do
    receive do: (:over -> :ok)
    send(a, :over)
    :passed
  end

  def ends_tells(a, b) do
    {w, r} = last_worker(a)
    send(a, {:live, w})
    send(w, :watching)
    receive do: (:watching -> :ok)
    send(w, :stop)
    :normal = down(r)
    send(b, :over)
    :told
  end

  # the monitor is taken away (with :flush) while its DOWN is behind the
  # worker's last message: alice does not wait for that message
  def unwatches_last(_bob, _carol) do
    pid = receive(do: ({:live, pid} -> pid))
    ref = Process.monitor(pid)
    receive do: (:over -> :ok)
    true = Process.demonitor(ref, [:flush])

    receive do
      {:last, _} -> :there
    after
      0 -> receive(do: ({:last, _} -> :later))
    end
  end

  # ---- a message of a to c is on its way while a process of c ends, and
  # carol has the DOWN of it (carol is told through b that it was sent)

  def sends_late(b, c) do
    :erlang.send(c, {:late, junk()}, [:nosuspend])
    send(b, :over)
    :sent
  end

  def passes_on(_a, c) do
    receive do: (:over -> :ok)
    send(c, :over)
    :passed
  end

  def hears_death(_a, _b) do
    receive do: (:over -> :ok)
    {_, r} = spawn_monitor(fn -> :ok end)
    :normal = down(r)

    receive do
      {:late, _} -> :there
    after
      0 -> receive(do: ({:late, _} -> :later))
    end
  end

  # the same for the noproc of a monitor of a process of her own node
  def hears_noproc(_a, _b) do
    receive do: (:over -> :ok)
    {w, r} = spawn_monitor(fn -> :ok end)
    :normal = down(r)
    :noproc = down(Process.monitor(w))

    receive do
      {:late, _} -> :there
    after
      0 -> receive(do: ({:late, _} -> :later))
    end
  end

  # ---- the server is killed and another takes the name while the request
  # of a call is on its way (its monitor has found the first)

  def asks_big(bob) do
    big = junk()
    receive do: (:ready -> :ok)

    reply =
      try do
        {:ok, GenServer.call({:srv, node(bob)}, {:add, big}, :infinity)}
      catch
        :exit, {why, _} -> {:exit, why}
      end

    send(bob, :asked)
    reply
  end

  def restarts(alice) do
    {:ok, first} = GenServer.start(Srv, 0, name: :srv)
    r = Process.monitor(first)
    send(alice, :ready)
    unless model?(), do: wait_watched(first)
    Process.exit(first, :kill)
    :killed = down(r)
    {:ok, second} = GenServer.start(Srv, 5, name: :srv)
    receive do: (:asked -> :ok)
    GenServer.call(second, {:add, 0}, :infinity)
  end

  # (until alice's monitor is there too)
  defp wait_watched(pid) do
    case Process.info(pid, :monitored_by) do
      {:monitored_by, [_, _ | _]} -> :ok
      _ -> wait_watched(pid)
    end
  end

  # ---- a server answers and ends, and the link goes: the answer can be
  # lost with it

  def asks_bye(_bob) do
    srv = receive(do: ({:live, pid} -> pid))

    try do
      {:bye, _} = GenServer.call(srv, :bye, :infinity)
      :bye
    catch
      :exit, {{:nodedown, _}, _} -> :nodedown
      :exit, {why, _} -> why
    end
  end

  def serves_bye(alice) do
    {:ok, srv} = GenServer.start(Bye, junk())
    r = Process.monitor(srv)
    send(alice, {:live, srv})
    _ = down(r)
    true = Node.disconnect(node(alice))
    :cut
  end

  # ---- demonitor without :flush, or with :info, when alice has heard of
  # the death from bob and the DOWN is on its way

  def unwatches_info(bob), do: unwatches(bob, fn ref -> Process.demonitor(ref, [:info]) end)

  def unwatches_flush_info(bob),
    do: unwatches(bob, fn ref -> Process.demonitor(ref, [:flush, :info]) end)

  def unwatches_plain(bob), do: unwatches(bob, fn ref -> Process.demonitor(ref) end)

  defp unwatches(bob, how) do
    {_pid, ref} = watched()
    receive do: (:over -> :ok)
    was = how.(ref)
    asks(bob)
    {was, receive(do: ({:DOWN, ^ref, _, _, _} -> :down), after: (0 -> :none))}
  end

  def tells_pongs(alice) do
    {w, r} = slow_worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    _ = down(r)
    send(alice, :over)
    pongs(alice)
    :told
  end

  defp await_mail do
    if Process.info(self(), :message_queue_len) == {:message_queue_len, 0} do
      Process.sleep(1)
      await_mail()
    end
  end

  # The same on one node: the worker tells its watchers one after the
  # other, first the one that tells alice; on a real node `crowd`
  # monitors are between the two.
  def unwatches_here(crowd) do
    alice = self()
    w = spawn(fn -> receive(do: (:stop -> :ok)) end)

    spawn(fn ->
      r = Process.monitor(w)
      send(alice, :first)
      _ = down(r)
      send(alice, :over)
    end)

    receive do: (:first -> :ok)

    if crowd > 0 do
      spawn(fn ->
        for _ <- 1..crowd, do: Process.monitor(w)
        send(alice, :crowd)
        Process.sleep(1_000)
      end)

      receive do: (:crowd -> :ok)
    end

    ref = Process.monitor(w)
    send(w, :stop)
    receive do: (:over -> :ok)
    was = Process.demonitor(ref, [:info])
    # (it was there no more: its message is, or it comes. If it was there no
    # message is to come: one would have come by then)
    if crowd > 0, do: if(was, do: Process.sleep(200), else: await_mail())
    {was, receive(do: ({:DOWN, ^ref, _, _, _} -> :down), after: (0 -> :none))}
  end

  # ---- a message sent through an alias that ends before it arrives

  def unaliases(bob) do
    a = Process.alias()
    send(bob, {:alias, a})
    _ = Process.unalias(a)
    first = receive(do: (:hello -> :hello), after: (0 -> :none))
    receive do: (:sent -> :ok)
    {first, receive(do: (:hello -> :hello), after: (0 -> :none))}
  end

  def sends_alias(alice) do
    receive do: ({:alias, a} -> send(a, :hello))
    send(alice, :sent)
    :sent
  end

  # ---- a message to a process that ends, and one to a name behind it

  def sends_two(bob) do
    w = receive(do: ({:live, w} -> w))
    send(w, :hello)
    send({:box, node(bob)}, :hello)
    :sent
  end

  def ends_first(alice) do
    true = Process.register(self(), :box)
    {w, r} = spawn_monitor(fn -> receive(do: (:stop -> :ok)) end)
    send(alice, {:live, w})
    send(w, :stop)
    :normal = down(r)
    receive do: (:hello -> :got)
  end

  # a process monitors a name, sends to it, and ends
  def helper_says(bob) do
    receive do: (:ready -> :ok)
    to = {:box, node(bob)}

    spawn(fn ->
      Process.monitor(to)
      send(to, :hello)
    end)

    :started
  end

  def boxes_hello(alice) do
    true = Process.register(self(), :box)
    send(alice, :ready)
    receive do: (:hello -> :got)
  end

  # ---- uses of a table of the own node while the worker's last message
  # and the DOWN are on their way (node_steps: :together)

  def works(_bob) do
    :ets.new(:out, [:named_table, :public])
    {_pid, ref} = watched()
    :ets.insert(:out, {:n, 1})
    :persistent_term.put({:out, :k}, 1)
    :ets.insert(:out, {:n, 2})
    early = receive(do: ({:last, _} -> :last), after: (0 -> :none))
    :ets.insert(:out, {:n, 3})
    why = down(ref)
    [{:n, n}] = :ets.lookup(:out, :n)
    {n, early, receive(do: ({:last, _} -> :last), after: (0 -> :none)), why}
  end

  def works_cuts(alice) do
    :ets.new(:jug, [:named_table, :public])
    {w, r} = last_worker(alice)
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    :normal = down(r)
    :ets.insert(:jug, {:n, 1})
    :ets.insert(:jug, {:n, 2})
    true = Node.disconnect(node(alice))
    :cut
  end
end
