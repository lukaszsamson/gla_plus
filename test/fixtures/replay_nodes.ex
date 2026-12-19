# Programs whose runs depend on when a signal between two nodes arrives,
# for the replay on real nodes (test/step130_replay_nodes_test.exs). The
# model finds a run with the end that a law forbids (`not_this/3`), and
# the script has to make that run happen.
#
# alice is on the left and is given bob, who is on the right.
defmodule Fix.ReplayNodes.Server do
  use GenServer

  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}
  def handle_call(:boom, _from, _n), do: raise(ArgumentError, "boom")
  def handle_cast({:add, k}, n), do: {:noreply, n + k}
  def handle_info({:nodeup, _}, n), do: {:noreply, n}
end

defmodule Fix.ReplayNodes do
  @compile {:no_warn_undefined, GlaPlus.Node}
  alias Fix.ReplayNodes.Server

  # the law: the process `name` does not end with this
  def not_this(view, name, value), do: view.result[name] != {:ok, value}

  def stays_up(view), do: view.down != [:right] or view.alive.bob

  def visible(bob) do
    :ok = :net_kernel.monitor_nodes(true, node_type: :all)
    true = Node.disconnect(node(bob))

    receive do
      {:nodedown, peer, [node_type: :visible]} when peer == node(bob) ->
        Node.list([:visible, :this])
    end
  end

  def stops(bob) do
    ref = Process.monitor(bob)
    :ok = GlaPlus.Node.stop(node(bob))
    receive do: ({:DOWN, ^ref, :process, ^bob, why} -> why)
  end

  def while_down(bob) do
    :ok = GlaPlus.Node.stop(node(bob))
    Node.connect(node(bob))
  end

  def restarts(bob) do
    :ok = GlaPlus.Node.stop(node(bob))
    :ok = GlaPlus.Node.start(node(bob))
    receive do: ({:hello, pid} -> pid != bob)
  end

  def twice(bob) do
    :ok = GlaPlus.Node.stop(node(bob))
    :ok = GlaPlus.Node.start(node(bob))
    first = receive do: ({:hello, pid} -> pid)
    :ok = GlaPlus.Node.stop(node(bob))
    :ok = GlaPlus.Node.start(node(bob))
    receive do: ({:hello, pid} -> pid != first and pid != bob)
  end

  def greets(alice) do
    send(alice, {:hello, self()})
    :ok
  end

  defp asks(bob) do
    send(bob, {:ask, self()})
    receive do: ({:answer, x} -> x)
  end

  defp answers(x) do
    receive do: ({:ask, from} -> send(from, {:answer, x}))
  end

  # ---- a message and a cast that are lost with the link, or not

  def sends_cuts(bob) do
    send(bob, :first)
    true = Node.disconnect(node(bob))
    asks(bob)
  end

  def got_first(_alice) do
    receive do
      {:ask, from} ->
        got = receive(do: (:first -> :got), after: (0 -> :lost))
        send(from, {:answer, got})
    end
  end

  def casts_cuts(bob) do
    server = asks(bob)
    GenServer.cast(server, {:add, 1})
    true = Node.disconnect(node(bob))
    GenServer.call(server, :get)
  end

  def serves(_alice) do
    {:ok, server} = GenServer.start(Server, 0)
    answers(server)
  end

  # ---- a worker ends and the link goes: what is alice told?

  def watches(bob) do
    worker = asks(bob)
    ref = Process.monitor(worker)
    send(worker, :stop)
    receive do: ({:DOWN, ^ref, :process, _, why} -> why)
  end

  def worker_cuts(alice) do
    {worker, ref} = spawn_monitor(fn -> receive(do: (:stop -> exit(:done))) end)
    answers(worker)
    receive do: ({:DOWN, ^ref, :process, _, _} -> :ok)
    true = Node.disconnect(node(alice))
  end

  # ... and bob tells her that it is over: is that before the DOWN?
  def watches_told(bob) do
    worker = asks(bob)
    ref = Process.monitor(worker)
    send(worker, :stop)
    receive do: (:over -> :ok)
    receive do: ({:DOWN, ^ref, :process, _, _} -> :down_first), after: (0 -> :told_first)
  end

  def worker_tells(alice) do
    {worker, ref} = spawn_monitor(fn -> receive(do: (:stop -> exit(:done))) end)
    answers(worker)
    receive do: ({:DOWN, ^ref, :process, _, _} -> :ok)
    send(alice, :over)
  end

  # ---- links: link/1 and unlink/1 that the other end does not hear of

  def links_cuts(bob) do
    Process.flag(:trap_exit, true)
    asks(bob)
    true = Process.link(bob)
    true = Node.disconnect(node(bob))
    why = receive(do: ({:EXIT, ^bob, why} -> why))
    {why, asks(bob)}
  end

  def unlinks_cuts(bob) do
    Process.flag(:trap_exit, true)
    true = Process.link(bob)
    asks(bob)
    true = Process.unlink(bob)
    true = Node.disconnect(node(bob))
    asks(bob)
  end

  def hears(alice) do
    Process.flag(:trap_exit, true)
    answers(:ready)
    # (the question comes over a new connection: what the end of the old
    # one has told bob is there)
    receive do
      {:ask, from} ->
        told = receive(do: ({:EXIT, ^alice, why} -> why), after: (0 -> :nothing))
        send(from, {:answer, told})
    end
  end

  # the exit signal of a link ends bob's worker, who does not trap exits
  def ends_linked(bob) do
    worker = asks(bob)
    true = Process.link(worker)
    asks(bob)
    exit(:shutdown)
  end

  def linked_worker(_alice) do
    {worker, ref} = spawn_monitor(fn -> receive(do: (:never -> :ok)) end)
    answers(worker)
    answers(:ready)
    receive do: ({:DOWN, ^ref, :process, _, why} -> why)
  end

  # ---- Process.exit/2 that is lost with the link

  def exits_cuts(bob) do
    worker = asks(bob)
    true = Process.exit(worker, :kill)
    true = Node.disconnect(node(bob))
    asks(bob)
  end

  def has_worker(_alice) do
    {worker, ref} = spawn_monitor(fn -> receive(do: (:never -> :ok)) end)
    answers(worker)

    receive do
      {:ask, from} ->
        ended = receive(do: ({:DOWN, ^ref, _, _, why} -> why), after: (0 -> :lives))
        send(from, {:answer, ended})
    end
  end

  # ---- a name that is taken while two messages to it are on their way

  def sends_name(bob) do
    send({:box, node(bob)}, 1)
    send({:box, node(bob)}, 2)
    :sent
  end

  def takes_name(_alice) do
    true = Process.register(self(), :box)
    receive do: (n -> n)
  end

  # ---- a server on the other node that raises

  def calls_boom(bob) do
    server = asks(bob)
    GenServer.call(server, :boom)
  catch
    :exit, {{%ArgumentError{}, _}, {GenServer, :call, _}} -> :raised
    :exit, {{:nodedown, _}, {GenServer, :call, _}} -> :nodedown
  end

  # ---- a question that is lost with the link: alice waits for ever

  def asks_cuts(bob) do
    send(bob, {:ask, self()})
    true = Node.disconnect(node(bob))
    receive do: ({:answer, x} -> x)
  end

  def answers_once(_alice), do: answers(:here)

  # ---- the end of the link, told by a message and by the node itself

  def hears_cut(bob) do
    :ok = :net_kernel.monitor_nodes(true)
    me = self()

    spawn(fn ->
      true = Node.disconnect(node(bob))
      send(me, :cut)
    end)

    receive do
      :cut -> :told
      {:nodedown, _} -> :nodedown
    end
  end

  # ... she waits for the message, and then for the other: the first
  # receive leaves the nodedown where it is
  def hears_cut_first(bob) do
    :ok = :net_kernel.monitor_nodes(true)
    me = self()

    spawn(fn ->
      true = Node.disconnect(node(bob))
      send(me, :cut)
    end)

    receive do: (:cut -> :ok)
    receive do: ({:nodedown, _} -> :both)
  end

  def idles(_alice), do: :ok

  # ---- a receive that gives up

  def gives_up(bob) do
    send(bob, {:ask, self()})
    receive do: ({:answer, x} -> x), after: (60_000 -> :gave_up)
  end

  # ---- three nodes: a sends to c and tells b, who tells c

  def sends_both(b, c) do
    send(c, :direct)
    send(b, :relay)
  end

  def relays(_a, c) do
    receive do: (:relay -> send(c, :relayed))
  end

  def hears_both(_a, _b) do
    receive do: (first -> first)
  end

  # ---- step 131: what a replay is told of the property

  # invariants that ask whether the run has ended: no run ends with this,
  # and nobody has this before the end
  def not_at_end(view, name, value),
    do: not (view.finished and view.result[name] == {:ok, value})

  def not_before_end(view, name, value),
    do: view.finished or view.result[name] != {:ok, value}

  # a task first: the code of Task is the model's, and has no stops
  def tasks_cuts(bob) do
    {:ok, _} = Task.start(fn -> :done end)
    sends_cuts(bob)
  end

  def clocked(bob) do
    time = System.system_time(:millisecond)
    Process.send_after(bob, {:time, time}, 60_000)
    :ok
  end

  def reads_time(_alice), do: receive(do: ({:time, time} -> time))

  def clock(:millisecond), do: 42
  def timer(pid, message, 60_000), do: send(pid, message)
  def erlang_timer(delay, pid, message), do: timer(pid, message, delay)
end
