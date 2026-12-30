# GenServer.call to a server on another node (test/step117_remote_call_test.exs).
#
# Two nodes, left and right. alice on the left is given bob's pid, bob on
# the right alice's; bob starts the server and tells alice its pid. The
# same functions run in the model and on two real nodes.
defmodule Fix.RemoteCall.Counter do
  use GenServer

  def init(n), do: {:ok, n}

  def handle_call(:inc, _from, n), do: {:reply, n + 1, n + 1}
  def handle_call(:get, _from, n), do: {:reply, n, n}

  # commits, takes the link to the caller's node away, and replies: the
  # reply is sent over a new link and the caller has been told nodedown
  def handle_call(:inc_cut, {pid, _tag}, n) do
    true = Node.disconnect(node(pid))
    {:reply, n + 1, n + 1}
  end

  # commits and tells a process of the caller's node to stop this node
  def handle_call({:inc_halt, helper}, _from, n) do
    send(helper, :halt)
    {:noreply, n + 1}
  end

  def handle_call(:boom, _from, n), do: {:stop, :boom, n}
  def handle_call(:never, _from, n), do: {:noreply, n}

  def handle_call({:later, time}, from, n) do
    Process.send_after(self(), {:answer, from}, time)
    {:noreply, n + 1}
  end

  def handle_cast(:inc, n), do: {:noreply, n + 1}

  def handle_info({:answer, from}, n) do
    GenServer.reply(from, n)
    {:noreply, n}
  end
end

# a gen_statem that answers a call with a reply action
defmodule Fix.RemoteCall.Door do
  @behaviour :gen_statem

  def callback_mode, do: :handle_event_function
  def init(state), do: {:ok, state, 0}

  def handle_event({:call, from}, _request, _state, n),
    do: {:keep_state, n + 1, [{:reply, from, n + 1}]}
end

# ... one whose actions answer twice (the caller's alias ends with the
# first reply; the second is dropped)
defmodule Fix.RemoteCall.Twice do
  @behaviour :gen_statem

  def callback_mode, do: :handle_event_function
  def init(n), do: {:ok, :open, n}

  def handle_event({:call, from}, _request, :open, n),
    do: {:keep_state, n + 1, [{:reply, from, n + 1}, {:reply, from, :again}]}
end

# ... and one that answers with :gen_statem.reply/2
defmodule Fix.RemoteCall.Gate do
  @behaviour :gen_statem

  def callback_mode, do: :handle_event_function
  def init(n), do: {:ok, :open, n}

  def handle_event({:call, from}, :inc, :open, n) do
    :gen_statem.reply(from, n + 1)
    {:keep_state, n + 1}
  end
end

defmodule Fix.RemoteCall.Laws do
  # the one increment the caller wants is counted at most once
  def at_most_once(view), do: view.state.counter in [nil, 0, 1]
end

defmodule Fix.RemoteCall do
  alias Fix.RemoteCall.Counter

  defp call(server, request, timeout \\ 5000) do
    {:ok, GenServer.call(server, request, timeout)}
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exit, reason}
  end

  # ---- the server's side: starts the counter, says where it is, and
  # answers what the counter has when it is asked
  def serves(alice) do
    {:ok, server} = GenServer.start(Counter, 0, name: :counter)
    send(alice, {:server, server})

    receive do
      {:value, from} -> send(from, {:value, GenServer.call(server, :get, :infinity)})
    end

    :served
  end

  defp server, do: receive(do: ({:server, pid} -> pid))

  defp value(bob) do
    send(bob, {:value, self()})
    receive do: ({:value, n} -> n)
  end

  # ---- the reply arrives
  def asks(bob) do
    server = server()
    {call(server, :inc), value(bob)}
  end

  # ---- by {name, node}
  def asks_name(bob) do
    _ = server()
    {call({:counter, node(bob)}, :inc), value(bob)}
  end

  # ---- a name nobody has on that node, and a server that is gone
  def asks_nobody(bob) do
    server = server()
    nobody = call({:nobody, node(bob)}, :inc)
    stopped = call(server, :boom)
    gone = call(server, :inc)
    {nobody, stopped, gone}
  end

  def serves_only(alice) do
    {:ok, server} = GenServer.start(Counter, 0, name: :counter)
    send(alice, {:server, server})
    :served
  end

  # ---- the server commits, the link goes, the reply is sent: the caller
  # has nodedown, the counter has counted, and the reply is in no mailbox
  def asks_cut(bob) do
    server = server()
    first = call(server, :inc_cut)
    # (bob's answer comes over the new link, after the server's reply)
    n = value(bob)
    {first, n, stray()}
  end

  defp stray do
    receive do
      m -> {:got, m}
    after
      0 -> :nothing
    end
  end

  # ---- a client that asks again after nodedown counts twice
  def asks_again(bob) do
    server = server()

    first = call(server, :inc_cut)

    second =
      case first do
        {:exit, {:nodedown, _}} -> call(server, :inc)
        _ -> :not_needed
      end

    {first, second, value(bob)}
  end

  # ---- the server's node stops while the caller waits
  def asks_halt(bob) do
    server = server()
    right = node(bob)
    me = self()

    helper =
      spawn(fn ->
        receive do: (:halt -> :ok)
        :ok = GlaPlus.Node.stop(right)
        send(me, :halted)
      end)

    first = call(server, {:inc_halt, helper}, :infinity)
    receive do: (:halted -> :ok)
    # the node is down: no link is made
    {first, call(server, :inc), call({:counter, right}, :inc)}
  end

  # ---- the call gives up, and the reply that comes later is dropped
  def asks_late(bob) do
    server = server()
    first = call(server, {:later, 1000}, 10)
    Process.sleep(1300)

    stray =
      receive do
        m -> {:got, m}
      after
        0 -> :nothing
      end

    {first, stray, value(bob)}
  end

  # ---- the link goes at any moment of the call: a process of the
  # caller's node takes it away
  def asks_race(bob) do
    server = server()
    right = node(bob)
    me = self()

    spawn(fn ->
      Node.disconnect(right)
      send(me, :cut)
    end)

    first = call(server, :inc)
    receive do: (:cut -> :ok)
    {first, value(bob)}
  end

  # ... and the server's node takes it away, when the caller has said
  # that it knows where the server is
  def asks_raced(bob) do
    server = server()
    send(bob, :got)
    first = call(server, :inc)
    receive do: (:cut -> :ok)
    {first, value(bob)}
  end

  def serves_cuts(alice) do
    {:ok, server} = GenServer.start(Counter, 0, name: :counter)
    send(alice, {:server, server})
    receive do: (:got -> :ok)
    Node.disconnect(node(alice))
    send(alice, :cut)

    receive do
      {:value, from} -> send(from, {:value, GenServer.call(server, :get, :infinity)})
    end

    :served
  end

  # ---- by a :global name
  def asks_global(bob) do
    _ = server()
    {call({:global, :counter}, :inc), value(bob)}
  end

  def serves_global(alice) do
    {:ok, server} = GenServer.start(Counter, 0, name: {:global, :counter})
    send(alice, {:server, server})

    receive do
      {:value, from} -> send(from, {:value, GenServer.call(server, :get, :infinity)})
    end

    :served
  end

  # ---- the caller's node has no link to the server's: the monitor of
  # the call makes it, unless the nodes do not connect by themselves
  def asks_apart(bob) do
    server = server()
    true = Node.disconnect(node(bob))
    first = call(server, :inc)
    true = Node.connect(node(bob))
    {first, value(bob)}
  end

  # ---- for a scenario with the counter as its server: one increment,
  # asked for again after nodedown, or not; and who takes the link away
  def insists(counter) do
    case call(counter, :inc) do
      {:exit, {:nodedown, _}} -> call(counter, :inc)
      first -> first
    end
  end

  def asks_once(counter), do: call(counter, :inc)

  def cuts(counter) do
    true = Node.disconnect(node(counter))
    :ok
  end

  # ---- :gen_statem.call, which is gen:call too, to a gen_statem
  def asks_gate(_bob) do
    gate = server()
    first = :gen_statem.call(gate, :inc)

    second =
      try do
        :gen_statem.call({:nobody, node(gate)}, :inc, 5000)
      catch
        :exit, reason -> {:exit, reason}
      end

    {first, second}
  end

  def serves_gate(alice) do
    {:ok, gate} = :gen_statem.start(Fix.RemoteCall.Gate, 0, [])
    send(alice, {:server, gate})
    :served
  end

  # ... and to one that answers with a reply action, or with two
  def serves_door(alice) do
    {:ok, door} = :gen_statem.start(Fix.RemoteCall.Door, :closed, [])
    send(alice, {:server, door})
    :served
  end

  def serves_twice(alice) do
    {:ok, door} = :gen_statem.start(Fix.RemoteCall.Twice, 0, [])
    send(alice, {:server, door})
    :served
  end

  def asks_twice(_bob) do
    door = server()
    first = :gen_statem.call(door, :inc)
    second = :gen_statem.call(door, :inc)

    stray =
      receive do
        m -> m
      after
        200 -> :nothing
      end

    {first, second, stray}
  end

  # (the second answer, for as long as it takes)
  def asks_waits(_bob) do
    door = server()
    first = :gen_statem.call(door, :inc)

    receive do
      m -> {first, m}
    end
  end

  # ---- a call with a time, and no clock: it gives up at any moment, and
  # a reply that comes after that is never in the mailbox
  def asks_soon(bob) do
    server = server()
    first = call(server, :inc, 50)
    n = value(bob)

    stray =
      receive do
        m -> {:got, m}
      after
        0 -> :nothing
      end

    {first, n, stray}
  end

  # ---- a cast to another node
  def casts(bob) do
    server = server()
    :ok = GenServer.cast(server, :inc)
    :ok = GenServer.cast({:counter, node(bob)}, :inc)
    {call(server, :get), value(bob)}
  end
end
