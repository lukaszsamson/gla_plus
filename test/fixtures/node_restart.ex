# A node that stops and starts again (test/step99_node_restart_test.exs).
#
# Two nodes, left and right: alice on the left is given bob's pid, bob on
# the right alice's. The right node is stopped and started by alice; the
# process it has when it starts again is given alice's pid, as bob was.
defmodule Fix.NodeRestart do
  # ---- a monitor, a link and a node monitor over a node that stops, and
  # what the node is to the other while it is down
  def watch(bob) do
    Process.flag(:trap_exit, true)
    right = node(bob)
    receive do: (:ready -> :ok)
    ref = Process.monitor(bob)
    named = Process.monitor({:srv, right})
    true = Process.link(bob)
    true = Node.monitor(right, true)
    :ok = GlaPlus.Node.stop(right)
    down = receive do: ({:DOWN, ^ref, :process, ^bob, reason} -> reason)
    down_named = receive do: ({:DOWN, ^named, :process, {:srv, ^right}, reason} -> reason)
    exit = receive do: ({:EXIT, ^bob, reason} -> reason)
    gone = receive do: ({:nodedown, ^right} -> :nodedown)
    # ... while it is down
    send(bob, :lost)
    send({:srv, right}, :lost)
    ref2 = Process.monitor(bob)
    down2 = receive do: ({:DOWN, ^ref2, :process, ^bob, reason} -> reason)
    true = Process.link(bob)
    exit2 = receive do: ({:EXIT, ^bob, reason} -> reason)
    true = Node.monitor(right, true)
    gone2 = receive do: ({:nodedown, ^right} -> :nodedown)
    {down, down_named, exit, gone, down2, exit2, gone2, Node.connect(right), Node.list()}
  end

  def named(alice) do
    true = Process.register(self(), :srv)
    send(alice, :ready)
    receive do: (:never -> :ok)
  end

  # ---- monitor_nodes: the stop is news, the start is none; the link is
  # made by the first message, of the new process here
  def news(bob) do
    right = node(bob)
    :ok = :net_kernel.monitor_nodes(true)
    :ok = GlaPlus.Node.stop(right)
    down = receive do: ({:nodedown, n} -> n)
    apart = Node.list()
    :ok = GlaPlus.Node.start(right)
    up = receive do: ({:nodeup, n} -> n)
    receive do: (:hello -> :ok)

    rest =
      receive do
        m -> {:got, m}
      after
        0 -> :nothing
      end

    {down, apart, up, rest, Node.list()}
  end

  def idle(_alice), do: receive(do: (:never -> :ok))

  def greets(alice) do
    :ok = :net_kernel.monitor_nodes(true)
    before = Node.list()
    send(alice, :hello)
    up = receive do: ({:nodeup, n} -> n)
    {before, up, Node.list()}
  end

  # ---- a server under a name: the name is the new process's when the node
  # is back, the pid of the old one is the pid of nobody
  def asks_twice(bob) do
    right = node(bob)
    receive do: (:ready -> :ok)
    first = ask(right)
    :ok = GlaPlus.Node.stop(right)
    :ok = GlaPlus.Node.start(right)
    new = receive do: ({:born, pid} -> pid)
    # nobody has the name yet, and nobody the old pid: the messages are lost
    send({:srv, right}, {:ping, self()})
    send(bob, {:ping, self()})
    send(new, :go)
    receive do: (:up -> :ok)
    second = ask(right)
    # the old pid: a message to it goes nowhere, a monitor says noproc
    send(first, {:ping, self()})
    ref = Process.monitor(first)
    old = receive do: ({:DOWN, ^ref, :process, ^first, reason} -> reason)

    rest =
      receive do
        m -> {:got, m}
      after
        0 -> :nothing
      end

    {first == bob, second == first, second == new, node(second) == node(first), old, rest}
  end

  defp ask(right) do
    send({:srv, right}, {:ping, self()})
    receive do: ({:pong, pid} -> pid)
  end

  def serves(alice) do
    true = Process.register(self(), :srv)
    send(alice, :ready)
    receive do: ({:ping, from} -> send(from, {:pong, self()}))
    receive do: (:never -> :ok)
  end

  def serves_later(alice) do
    send(alice, {:born, self()})
    receive do: (:go -> :ok)
    true = Process.register(self(), :srv)
    send(alice, :up)
    receive do: ({:ping, from} -> send(from, {:pong, self()}))

    receive do
      m -> {:got, m}
    after
      0 -> :served
    end
  end

  def serves_again(alice) do
    true = Process.register(self(), :srv)
    send(alice, :up)

    receive do
      {:ping, from} ->
        send(from, {:pong, self()})
        :served
    after
      3000 -> :nobody_asked
    end
  end

  # ---- :pg: the members of the node go with it, and the scope of the new
  # node has those that join it
  def pg_watch(bob) do
    right = node(bob)
    {:ok, _} = :pg.start_link(:team)
    pg_wait([bob])
    :ok = GlaPlus.Node.stop(right)
    pg_wait([])
    :ok = GlaPlus.Node.start(right)
    new = receive do: ({:joined, pid} -> pid)
    pg_wait([new])
    {:back, new == bob}
  end

  def pg_member(_alice) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    receive do: (:never -> :ok)
  end

  def pg_member_again(alice) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    send(alice, {:joined, self()})
    :pg.get_local_members(:team, :workers) == [self()]
  end

  defp pg_wait(pids) do
    if Enum.sort(:pg.get_members(:team, :workers)) != Enum.sort(pids), do: pg_wait(pids)
  end

  # ---- a fault: a client that keeps the pid it was given first. After the
  # node has started again nobody answers at that pid.
  def keeps_pid(bob), do: client(bob, fn _right, pid -> pid end)
  # ... and one that asks at the name
  def keeps_name(bob), do: client(bob, fn right, _pid -> {:srv, right} end)

  defp client(bob, address) do
    right = node(bob)
    receive do: (:ready -> :ok)
    pid = ask(right)
    :ok = GlaPlus.Node.stop(right)
    :ok = GlaPlus.Node.start(right)
    receive do: (:up -> :ok)
    send(address.(right, pid), {:ping, self()})

    receive do
      {:pong, _} -> :answered
    after
      2000 -> :no_answer
    end
  end

  def answered(view), do: view.result.alice == {:ok, :answered}

  # ---- what a node had is gone when it starts again, each time: a table,
  # a persistent term, a name, a process, a server (whose terminate/2
  # does not run: the node is halted)
  def cycles(bob) do
    right = node(bob)
    receive do: (:ready -> :ok)
    :ok = GlaPlus.Node.stop(right)
    :ok = GlaPlus.Node.start(right)
    first = receive do: ({:fresh, found} -> found)
    :ok = GlaPlus.Node.stop(right)
    :ok = GlaPlus.Node.start(right)
    second = receive do: ({:fresh, found} -> found)

    terminated =
      receive do
        :terminated -> true
      after
        0 -> false
      end

    {first, second, terminated}
  end

  def keeps(alice) do
    settle(alice)
    send(alice, :ready)
    receive do: (:never -> :ok)
  end

  def fresh_then_waits(alice) do
    send(alice, {:fresh, fresh(alice)})
    receive do: (:never -> :ok)
  end

  def fresh_then_ends(alice) do
    found = fresh(alice)
    send(alice, {:fresh, found})
    :ended
  end

  defp fresh(alice) do
    found =
      {:ets.info(:kept), :persistent_term.get(:kept, :none), Process.whereis(:srv),
       Process.whereis(:helper), Process.whereis(:server)}

    settle(alice)
    found
  end

  defp settle(alice) do
    :kept = :ets.new(:kept, [:named_table])
    true = :ets.insert(:kept, {:key, 1})
    :ok = :persistent_term.put(:kept, 1)
    true = Process.register(self(), :srv)
    helper = spawn(fn -> receive do: (:never -> :ok) end)
    true = Process.register(helper, :helper)
    {:ok, _} = GenServer.start(Fix.NodeRestart.Server, alice, name: :server)
    :ok
  end

  defmodule Server do
    use GenServer

    def init(alice) do
      Process.flag(:trap_exit, true)
      {:ok, alice}
    end

    def terminate(_reason, alice), do: send(alice, :terminated)
  end

  # ---- what is not modelled
  def stops(bob), do: GlaPlus.Node.stop(node(bob))
  def stops_itself(_bob), do: GlaPlus.Node.stop(node())
  def stops_nobody(_bob), do: GlaPlus.Node.stop(:nowhere@nohost)

  def starts_twice(bob) do
    :ok = GlaPlus.Node.stop(node(bob))
    :ok = GlaPlus.Node.start(node(bob))
    :ok = GlaPlus.Node.stop(node(bob))
    :ok = GlaPlus.Node.start(node(bob))
  end

  def stops_with_global(bob) do
    :yes = :global.register_name(:one, self())
    GlaPlus.Node.stop(node(bob))
  end

  def global_after(bob) do
    :ok = GlaPlus.Node.stop(node(bob))
    :global.whereis_name(:one)
  end

  def done(_alice), do: :ok
end

# Three nodes a, b and c; every process is given the pids of the two
# others in the order of the nodes. b is the node that stops.
defmodule Fix.NodeRestart3 do
  # ---- a client that asks again: the server takes the request and the
  # node stops before it answers; the client hears of that and asks the
  # server of the new node
  def retries(bob, _carol) do
    b = node(bob)
    receive do: (:ready -> :ok)
    {first, _} = request(b)
    receive do: (:up -> :ok)
    {second, pid} = request(b)
    {first, second, pid == bob}
  end

  defp request(b) do
    ref = Process.monitor({:srv, b})
    send({:srv, b}, {:ping, self()})

    receive do
      {:pong, pid} ->
        true = Process.demonitor(ref, [:flush])
        {:answered, pid}

      {:DOWN, ^ref, :process, _, reason} ->
        {reason, nil}
    end
  end

  def slow_server(alice, carol) do
    true = Process.register(self(), :srv)
    send(alice, :ready)
    receive do: ({:ping, _from} -> send(carol, :now))
    receive do: (:never -> :ok)
  end

  def server_again(alice, _carol) do
    true = Process.register(self(), :srv)
    send(alice, :up)
    receive do: ({:ping, from} -> send(from, {:pong, self()}))
    :served
  end

  def operator(_alice, bob) do
    receive do: (:now -> :ok)
    :ok = GlaPlus.Node.stop(node(bob))
    :ok = GlaPlus.Node.start(node(bob))
  end

  # ---- every node is told of the stop; the links to the new node are made
  # one by one, by who uses them
  def told_a(bob, carol) do
    :ok = :net_kernel.monitor_nodes(true)
    send(carol, :ready)
    down = receive do: ({:nodedown, n} -> n)
    receive do: (:restarted -> :ok)
    without = Enum.sort(Node.list())
    true = Node.connect(node(bob))
    up = receive do: ({:nodeup, n} -> n)
    {down, without, up, Enum.sort(Node.list())}
  end

  def told_b(_alice, _carol), do: receive(do: (:never -> :ok))
  def told_b_again(_alice, _carol), do: :started

  def told_c(alice, bob) do
    :ok = :net_kernel.monitor_nodes(true)
    receive do: (:ready -> :ok)
    :ok = GlaPlus.Node.stop(node(bob))
    down = receive do: ({:nodedown, n} -> n)
    :ok = GlaPlus.Node.start(node(bob))
    send(alice, :restarted)
    {down, Node.list()}
  end

  # ---- a restart during a partition: a has taken its link to b; b stops
  # and starts, which c is told and a is not; a connects to the new node
  # and reaches the new server
  def apart_a(bob, carol) do
    b = node(bob)
    :ok = :net_kernel.monitor_nodes(true)
    ref = Process.monitor(bob)
    receive do: (:ready -> :ok)
    true = Node.disconnect(b)
    down = receive do: ({:nodedown, n} -> n)
    why = receive do: ({:DOWN, ^ref, :process, ^bob, reason} -> reason)
    send(carol, :cut)
    receive do: (:restarted -> :ok)

    told =
      receive do
        m -> {:got, m}
      after
        0 -> :nothing
      end

    true = Node.connect(b)
    up = receive do: ({:nodeup, n} -> n)
    send({:srv, b}, {:ping, self()})
    new = receive do: ({:pong, pid} -> pid)
    {down, why, told, up, new == bob, Enum.sort(Node.list())}
  end

  def apart_b(alice, _carol) do
    true = Process.register(self(), :srv)
    send(alice, :ready)
    receive do: (:never -> :ok)
  end

  def apart_b_again(_alice, carol) do
    true = Process.register(self(), :srv)
    send(carol, :registered)
    receive do: ({:ping, from} -> send(from, {:pong, self()}))
    Enum.sort(Node.list())
  end

  def apart_c(alice, bob) do
    b = node(bob)
    :ok = :net_kernel.monitor_nodes(true)
    receive do: (:cut -> :ok)
    :ok = GlaPlus.Node.stop(b)
    down = receive do: ({:nodedown, n} -> n)
    :ok = GlaPlus.Node.start(b)
    receive do: (:registered -> :ok)
    up = receive do: ({:nodeup, n} -> n)
    send(alice, :restarted)
    {down, up, Enum.sort(Node.list())}
  end

  # ---- the node is stopped at any moment of a client's request (a fault
  # the scenario places nowhere in particular)
  def asks_once(bob, _carol) do
    b = node(bob)
    ref = Process.monitor({:srv, b})
    send({:srv, b}, {:ping, self()})

    receive do
      {:pong, _} -> :answered
      {:DOWN, ^ref, :process, _, reason} -> reason
    end
  end

  def serves_once(alice, _carol) do
    true = Process.register(self(), :srv)
    send(alice, :go)
    receive do: ({:ping, from} -> send(from, {:pong, self()}))
    :served
  end

  def asks_when_told(bob, carol) do
    receive do: (:go -> :ok)
    send(carol, :go)
    asks_once(bob, carol)
  end

  def stops_any_time(_alice, bob) do
    receive do: (:go -> :ok)
    GlaPlus.Node.stop(node(bob))
  end
end
