# A monitor of a process of another node that is there: the request is on
# its way (test/step129_monitor_on_its_way_test.exs).
#
# The same functions run in the model and on real nodes: alice, bob (and
# carol), each on a node of its own and given the others.
defmodule Fix.MonitorOnItsWay do
  defmodule Srv do
    use GenServer
    def init(n), do: {:ok, n}
    def handle_call(:add, _from, n), do: {:reply, n + 1, n + 1}
    def handle_info(:stop, n), do: {:stop, :shutdown, n}
  end

  # (the model's nodes have these names, real nodes do not)
  defp model?, do: node() in [:left, :right, :a, :b, :c]

  # A large message ahead on the connection: what the sender sends next
  # is behind it. On real nodes the sender does not wait for room on the
  # connection, now or later (async_dist: a monitor waits too).
  defp ahead(to) do
    unless model?(), do: :erlang.process_flag(:async_dist, true)
    send(to, {:ahead, if(model?(), do: 1, else: :binary.copy(<<0>>, 64_000_000))})
  end

  defp down(ref), do: receive(do: ({:DOWN, ^ref, :process, _, why} -> why))

  defp there(ref),
    do: receive(do: ({:DOWN, ^ref, :process, _, why} -> why), after: (0 -> :none))

  defp live, do: receive(do: ({:live, pid} -> pid))

  defp asks(bob) do
    send(bob, :ping)
    receive do: (:pong -> :ok)
  end

  defp pongs(alice) do
    receive do: (:ping -> send(alice, :pong))
  end

  # ---- the link between the nodes goes while a message and then a
  # monitor are on their way: the message is lost

  def sends_watches_cuts(bob) do
    asks(bob)
    ahead(bob)
    send(bob, :note)
    ref = Process.monitor(bob)
    true = Node.disconnect(node(bob))
    why = down(ref)
    send(bob, :over)
    asks(bob)
    why
  end

  # ... a server's cast
  def casts_watches_cuts(bob) do
    asks(bob)
    ahead(bob)
    GenServer.cast(bob, :note)
    ref = Process.monitor(bob)
    true = Node.disconnect(node(bob))
    why = down(ref)
    send(bob, :over)
    asks(bob)
    why
  end

  def hears_note(alice) do
    pongs(alice)
    receive do: (:over -> :ok)

    got =
      receive do
        :note -> :got
        {:"$gen_cast", :note} -> :got
      after
        0 -> :lost
      end

    pongs(alice)
    got
  end

  # ---- the process ends before the request arrives (three nodes: the
  # worker is carol's, and is told to end through bob)

  def watches_late(bob, carol) do
    w = live()
    ahead(carol)
    ref = Process.monitor(w)
    send(bob, :over)
    down(ref)
  end

  # the same with an alias, as gen_server:send_request/2 makes it
  def requests_late(bob, carol) do
    srv = live()
    ahead(carol)
    id = :gen_server.send_request(srv, :add)
    send(bob, :over)

    case :gen_server.receive_response(id, :infinity) do
      {:reply, n} -> n
      {:error, {why, _}} -> why
    end
  end

  # a call: nobody can tell that it is under way
  def calls_late(bob, carol) do
    srv = live()
    send(bob, :over)
    ahead(carol)

    try do
      GenServer.call(srv, :add, :infinity)
    catch
      :exit, {why, _} -> why
    end
  end

  def passes(_alice, carol) do
    receive do: (:over -> send(carol, :stop_it))
    :passed
  end

  def ends_worker(alice, _bob) do
    {w, r} = spawn_monitor(fn -> receive do: (:stop -> exit(:shutdown)) end)
    send(alice, {:live, w})
    receive do: (:stop_it -> send(w, :stop))
    down(r)
  end

  def ends_server(alice, _bob) do
    {:ok, srv} = GenServer.start(Srv, 0)
    r = Process.monitor(srv)
    send(alice, {:live, srv})
    receive do: (:stop_it -> send(srv, :stop))
    down(r)
  end

  # ---- the order: what is sent after the monitor is behind it

  def watches_stops(bob) do
    w = live()
    ahead(bob)
    ref = Process.monitor(w)
    send(w, :stop)
    down(ref)
  end

  # ... and what is sent before it ahead
  def stops_watches(bob) do
    w = live()
    ahead(bob)
    send(w, :stop)
    ref = Process.monitor(w)
    down(ref)
  end

  def ends_one(alice) do
    {w, r} = spawn_monitor(fn -> receive do: (:stop -> exit(:shutdown)) end)
    send(alice, {:live, w})
    down(r)
  end

  # ---- demonitor while the request is on its way

  def unwatches_cuts(bob) do
    asks(bob)
    ahead(bob)
    ref = Process.monitor(bob)
    was = Process.demonitor(ref, [:info])
    true = Node.disconnect(node(bob))
    first = there(ref)
    send(bob, :over)
    asks(bob)
    {was, first, there(ref)}
  end

  # ... after the link has gone
  def cut_unwatches(bob) do
    asks(bob)
    ahead(bob)
    ref = Process.monitor(bob)
    true = Node.disconnect(node(bob))
    was = Process.demonitor(ref, [:flush, :info])
    send(bob, :over)
    asks(bob)
    {was, there(ref)}
  end

  def answers(alice) do
    pongs(alice)
    receive do: (:over -> :ok)
    pongs(alice)
    :told
  end

  # ---- a call while another process of the node takes the link away

  def calls_cut(bob) do
    srv = live()
    me = self()

    spawn(fn ->
      receive do: (:go -> :ok)
      true = Node.disconnect(node(bob))
      send(me, :cut)
    end)
    |> send(:go)

    ahead(bob)

    got =
      try do
        GenServer.call(srv, :add, :infinity)
      catch
        :exit, {{:nodedown, _}, _} -> :nodedown
      end

    receive do: (:cut -> :ok)
    send(bob, :over)
    got
  end

  def serves(alice) do
    {:ok, srv} = GenServer.start(Srv, 0)
    send(alice, {:live, srv})
    receive do: (:over -> :ok)
    GenServer.call(srv, :add)
  end

  # ---- the order with messages to another process of that node (one
  # connection, so one line; w is carol's process)

  # a message to carol, then the monitor: who has the DOWN knows that the
  # message is there
  def notes_watches(bob, carol) do
    w = live()
    ahead(carol)
    send(carol, :note)
    ref = Process.monitor(w)
    send(w, :stop)
    why = down(ref)
    send(bob, :over)
    why
  end

  def hears_first(alice, _bob) do
    w = spawn(fn -> receive do: (:stop -> exit(:shutdown)) end)
    send(alice, {:live, w})

    receive do
      :note -> :note_first
      :stop_it -> :news_first
    end
  end

  # (the large message itself, which goes in pieces)
  def large_watches(bob, carol) do
    w = live()
    ahead(carol)
    ref = Process.monitor(w)
    send(w, :stop)
    why = down(ref)
    send(bob, :over)
    why
  end

  def hears_large(alice, _bob) do
    w = spawn(fn -> receive do: (:stop -> exit(:shutdown)) end)
    send(alice, {:live, w})

    receive do
      {:ahead, _} -> :large_first
      :stop_it -> :news_first
    end
  end

  # the monitor, then a message to carol, who ends w
  def watches_notes(_bob, carol) do
    w = live()
    ahead(carol)
    ref = Process.monitor(w)
    send(carol, :note)
    down(ref)
  end

  def idles(_alice, _carol), do: :idle

  def note_ends(alice, _bob) do
    w = spawn(fn -> receive do: (:stop -> exit(:shutdown)) end)
    send(alice, {:live, w})
    receive do: (:note -> send(w, :stop))
    :ended
  end

  # ---- node_steps: :together, with uses of a table around the monitor

  def works_watches(bob) do
    :ets.new(:out, [:named_table, :public])
    w = live()
    :ets.insert(:out, {:n, 1})
    :ets.insert(:out, {:n, 2})
    send(bob, :go)
    ref = Process.monitor(w)
    :ets.insert(:out, {:n, 3})
    [{:n, n}] = :ets.lookup(:out, :n)
    {n, down(ref)}
  end

  def works_ends(alice) do
    {w, r} =
      spawn_monitor(fn ->
        receive do: (:stop -> :ok)
        :ets.new(:jug, [:named_table, :public])
        :ets.insert(:jug, {:n, 1})
        :ets.insert(:jug, {:n, 2})
        [{:n, n}] = :ets.lookup(:jug, :n)
        exit({:shutdown, n})
      end)

    send(alice, {:live, w})
    receive do: (:go -> send(w, :stop))
    down(r)
  end
end
