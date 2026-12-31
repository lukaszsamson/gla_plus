# A name of another node is looked up when the signal arrives
# (test/step119_late_lookup_test.exs).
#
# The same functions run in the model and on real nodes: on three
# (alice on a, bob on b, carol on c; each is given the two others) and
# on two (alice on the left, bob on the right; each is given the other).
defmodule Fix.LateLookup.Counter do
  use GenServer

  def init(n), do: {:ok, n}

  def handle_call(:inc, _from, n), do: {:reply, n + 1, n + 1}
  def handle_call(:get, _from, n), do: {:reply, n, n}

  def handle_cast(:inc, n), do: {:noreply, n + 1}
end

defmodule Fix.LateLookup do
  alias Fix.LateLookup.Counter

  defp call(server, request, timeout \\ :infinity) do
    {:ok, GenServer.call(server, request, timeout)}
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exit, reason}
  end

  defp get(server), do: GenServer.call(server, :get, :infinity)

  # the hellos that are in the mailbox, in their order
  defp hellos do
    first =
      receive do
        {:hello, n} -> [n]
      after
        0 -> []
      end

    second =
      receive do
        {:hello, n} -> [n]
      after
        0 -> []
      end

    first ++ second
  end

  defp box, do: spawn(fn -> receive(do: (:stop -> :ok)) end)

  defp down(ref) do
    receive do
      {:DOWN, ^ref, :process, what, why} -> {what, why}
    end
  end

  # ==== three nodes: the name is taken because of something the sender
  # did after it had sent. alice sends to the name on c, and then tells
  # bob, who tells carol, who takes the name. Looked up when alice sends,
  # nobody has the name.

  def relays(_alice, carol) do
    receive do: (:go -> send(carol, :go))
    :relayed
  end

  # (for nodes a and c that have no link and make none: what alice sends
  # to carol is not sent either)
  def relays_both(_alice, carol) do
    receive do
      :go ->
        send(carol, :go)
        send(carol, :done)
    end

    :relayed
  end

  # ---- send. `:done` is a message of alice to carol, as the hellos are
  # signals of alice to carol's node: it arrives after them.
  def sends(bob, carol) do
    name = {:box, node(carol)}
    send(name, {:hello, 1})
    send(name, {:hello, 2})
    send(bob, :go)
    send(carol, :done)
    :sent
  end

  def takes_name(_alice, _bob) do
    receive do: (:go -> :ok)
    true = Process.register(self(), :box)
    receive do: (:done -> :ok)
    hellos()
  end

  # ---- GenServer.cast
  def casts(bob, carol) do
    :ok = GenServer.cast({:counter, node(carol)}, :inc)
    send(bob, :go)
    send(carol, {:value, self()})
    receive do: ({:value, n} -> n)
  end

  # ---- GenServer.call: alice tells bob first (the call waits)
  def asks(bob, carol) do
    send(bob, :go)
    reply = call({:counter, node(carol)}, :inc)
    send(carol, {:value, self()})
    {reply, receive(do: ({:value, n} -> n))}
  end

  def serves_on_go(_alice, _bob) do
    receive do: (:go -> :ok)
    {:ok, server} = GenServer.start(Counter, 0, name: :counter)

    receive do
      {:value, from} -> send(from, {:value, get(server)})
    end

    :served
  end

  # ---- Process.monitor
  def watches(bob, carol) do
    ref = Process.monitor({:box, node(carol)})
    send(bob, :go)
    send(carol, :done)
    down(ref)
  end

  def boxes_on_go(_alice, _bob) do
    receive do: (:go -> :ok)
    box = box()
    true = Process.register(box, :box)
    receive do: (:done -> :ok)
    send(box, :stop)
    :boxed
  end

  # ==== two nodes

  # ---- the name is there before anything is sent to it
  def sends_after(bob) do
    receive do: (:ready -> :ok)
    name = {:box, node(bob)}
    send(name, {:hello, 1})
    send(name, {:hello, 2})
    send(bob, :done)
    :sent
  end

  def has_name(alice) do
    true = Process.register(self(), :box)
    send(alice, :ready)
    receive do: (:done -> :ok)
    hellos()
  end

  # ---- sent and taken at any moment, neither because of the other
  def sends_now(bob) do
    name = {:box, node(bob)}
    send(name, {:hello, 1})
    send(name, {:hello, 2})
    send(bob, :done)
    :sent
  end

  def takes_name_now(_alice) do
    true = Process.register(self(), :box)
    receive do: (:done -> :ok)
    hellos()
  end

  # ---- nobody ever has the name
  def never_takes(_alice) do
    receive do: (:done -> :ok)
    hellos()
  end

  # The time of a call that nobody answers. In the model a call that is
  # answered is so before any time passes. A real answer has to come within
  # it: a slow machine must not make a timeout of a call that was answered.
  defp limit, do: if(node() in [:left, :right], do: 100, else: 10_000)

  # ---- the name goes from one server to another while a call is made.
  # The call has a time: a monitor that finds the first server and a
  # request that finds nobody is a call that waits until its time is up.
  def asks_moving(bob) do
    receive do: (:ready -> :ok)
    reply = call({:counter, node(bob)}, :inc, limit())
    send(bob, {:values, self()})
    {reply, receive(do: ({:values, v} -> v))}
  end

  def moves(alice) do
    {:ok, first} = GenServer.start(Counter, 0)
    {:ok, second} = GenServer.start(Counter, 100)
    true = Process.register(first, :counter)
    send(alice, :ready)
    true = Process.unregister(:counter)
    true = Process.register(second, :counter)

    receive do
      {:values, from} -> send(from, {:values, {get(first), get(second)}})
    end

    :moved
  end

  # ---- the server ends and a new one takes the name
  def asks_restarted(bob) do
    receive do: (:ready -> :ok)
    reply = call({:counter, node(bob)}, :inc, limit())
    send(bob, {:value, self()})
    {reply, receive(do: ({:value, v} -> v))}
  end

  def restarts(alice) do
    {:ok, first} = GenServer.start(Counter, 0, name: :counter)
    ref = Process.monitor(first)
    send(alice, :ready)
    Process.exit(first, :kill)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    {:ok, second} = GenServer.start(Counter, 100, name: :counter)

    receive do
      {:value, from} -> send(from, {:value, get(second)})
    end

    :restarted
  end

  # ---- a monitor of a name: of a process that has it, of nobody
  def watches_named(bob) do
    receive do: (:ready -> :ok)
    name = {:box, node(bob)}
    ref = Process.monitor(name)
    # (to the name too: behind the monitor)
    send(name, :stop)
    down(ref)
  end

  def watches_nobody(bob) do
    receive do: (:ready -> :ok)
    down(Process.monitor({:nobody, node(bob)}))
  end

  def boxes(alice) do
    true = Process.register(box(), :box)
    send(alice, :ready)
    :boxed
  end

  # ---- the link goes while the monitor, or its noproc, is on its way
  def watches_cut(bob) do
    receive do: (:ready -> :ok)
    ref = Process.monitor({:box, node(bob)})
    true = Node.disconnect(node(bob))
    down(ref)
  end

  def watches_nobody_cut(bob) do
    receive do: (:ready -> :ok)
    ref = Process.monitor({:nobody, node(bob)})
    true = Node.disconnect(node(bob))
    down(ref)
  end

  # ---- the same for a pid of a process that is gone (no name)
  def watches_dead_cut(bob) do
    pid = receive(do: ({:dead, pid} -> pid))
    ref = Process.monitor(pid)
    true = Node.disconnect(node(bob))
    {_pid, why} = down(ref)
    why
  end

  def sends_dead(alice) do
    {pid, ref} = spawn_monitor(fn -> :ok end)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    send(alice, {:dead, pid})
    :sent
  end

  # (step 120, test/step120_dead_monitor_test.exs) no link goes: noproc
  def watches_dead(_bob) do
    pid = receive(do: ({:dead, pid} -> pid))
    {_pid, why} = down(Process.monitor(pid))
    why
  end

  # a round trip behind the monitor, then the link goes: the node's noproc
  # is ahead of bob's pong on the connection
  def watches_dead_asks_cut(bob) do
    pid = receive(do: ({:dead, pid} -> pid))
    ref = Process.monitor(pid)
    send(bob, {:ping, self()})
    receive do: (:pong -> :ok)
    true = Node.disconnect(node(bob))
    {_pid, why} = down(ref)
    why
  end

  def sends_dead_pongs(alice) do
    {pid, ref} = spawn_monitor(fn -> :ok end)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    send(alice, {:dead, pid})
    receive do: ({:ping, from} -> send(from, :pong))
    :sent
  end

  # the monitor is taken away at once: no DOWN message comes later
  def unwatches_dead(bob) do
    pid = receive(do: ({:dead, pid} -> pid))
    ref = Process.monitor(pid)
    true = Process.demonitor(ref, [:flush])
    send(bob, {:ping, self()})
    receive do: (:pong -> :ok)

    receive do
      {:DOWN, _, _, _, _} = m -> m
    after
      0 -> :nothing
    end
  end

  # the node stops
  def watches_dead_halt(bob) do
    pid = receive(do: ({:dead, pid} -> pid))
    right = node(bob)
    ref = Process.monitor(pid)
    :ok = GlaPlus.Node.stop(right)
    {_pid, why} = down(ref)
    why
  end

  # GenServer.call to the pid, and bob takes the link away
  def asks_dead(bob) do
    pid = receive(do: ({:dead, pid} -> pid))
    send(bob, :got)

    case call(pid, :inc) do
      {:exit, {:nodedown, _}} -> {:exit, :nodedown}
      other -> other
    end
  end

  def sends_dead_cuts(alice) do
    {pid, ref} = spawn_monitor(fn -> :ok end)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    send(alice, {:dead, pid})
    receive do: (:got -> :ok)
    true = Node.disconnect(node(alice))
    :cut
  end

  def sends_dead_waits(alice) do
    {pid, ref} = spawn_monitor(fn -> :ok end)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    send(alice, {:dead, pid})
    receive do: (:got -> :ok)
    :sent
  end

  # ---- the node stops
  def watches_halt(bob) do
    receive do: (:ready -> :ok)
    right = node(bob)
    ref = Process.monitor({:box, right})
    :ok = GlaPlus.Node.stop(right)
    down(ref)
  end

  # ---- a monitor that is taken away while it is on its way
  def unwatches(bob) do
    receive do: (:ready -> :ok)
    name = {:box, node(bob)}
    ref = Process.monitor(name)
    gone = Process.demonitor(ref, [:info])
    send(name, :stop)
    send(bob, {:alive?, self()})

    stray =
      receive do
        {:alive, false} ->
          receive do
            {:DOWN, _, _, _, _} = m -> m
          after
            0 -> :nothing
          end
      end

    {gone, stray}
  end

  def boxes_tells(alice) do
    box = box()
    true = Process.register(box, :box)
    ref = Process.monitor(box)
    send(alice, :ready)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)

    receive do
      {:alive?, from} -> send(from, {:alive, Process.alive?(box)})
    end

    :boxed
  end
end
