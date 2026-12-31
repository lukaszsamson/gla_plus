# Programs for test/step216_*_test.exs: what the reviews of 90c1491 found in
# the laws, in `eventually:` and in the checks by name.
defmodule Fix.Step216.Live do
  @moduledoc "A timer that is due beside processes that never stop talking."

  def ping(other) do
    send(other, {:ping, self()})
    receive do: (:pong -> ping(other))
  end

  def pong(_other), do: pong()

  def pong do
    receive do
      {:ping, from} ->
        send(from, :pong)
        pong()

      :stop ->
        :stopped
    end
  end

  def waits do
    Process.send_after(self(), :wake, 5)
    receive do: (:wake -> :woken)
  end

  def waits_after do
    receive do
      :never -> :no
    after
      5 -> :woken
    end
  end

  # For real nodes: both in one function of the left node.
  def left(right) do
    me = self()
    spawn(fn -> ping(right) end)
    spawn(fn -> send(me, waits()) end)

    said =
      receive do
        :woken -> :woken
      after
        5_000 -> :never
      end

    send(right, :stop)
    said
  end

  def right(_left), do: pong()

  # A member of a :pg group ends beside two nodes that talk for ever.
  def member do
    {:ok, _} = :pg.start_link(:scope216)
    pid = spawn(fn -> receive do: (:go -> :ok) end)
    :ok = :pg.join(:scope216, :g, pid)
    {_ref, [^pid]} = :pg.monitor(:scope216, :g)
    send(pid, :go)
    receive do: ({_, :leave, :g, [^pid]} -> :left)
  end

  # Signals inside a node, for ever: link and unlink, exit signals.
  def links(other) do
    Process.link(other)
    Process.unlink(other)
    send(other, {:ping, self()})
    receive do: (:pong -> links(other))
  end

  def exits(other) do
    send(other, {:ready?, self()})
    receive do: (:pong -> exit_signals(other))
  end

  defp exit_signals(other) do
    Process.exit(other, {:ping, self()})
    receive do: (:pong -> exit_signals(other))
  end

  def traps do
    Process.flag(:trap_exit, true)
    receive do: ({:ready?, from} -> send(from, :pong))
    trapped()
  end

  defp trapped do
    receive do: ({:EXIT, _, {:ping, from}} -> send(from, :pong))
    trapped()
  end

  # The DOWN of a process that is gone, beside the answers of another node.
  def hears(other) do
    pid = spawn(fn -> :ok end)
    wait_gone(pid)
    ref = Process.monitor(pid)
    pings_until(other, ref)
  end

  defp wait_gone(pid), do: if(Process.alive?(pid), do: wait_gone(pid))

  defp pings_until(other, ref) do
    send(other, {:ping, self()})

    receive do
      {:DOWN, ^ref, _, _, reason} ->
        send(other, :stop)
        reason

      :pong ->
        pings_until(other, ref)
    end
  end

  def idle, do: receive(do: (:never -> :ok))

  def done(view, name), do: match?({:ok, _}, view.result[name])
  def started(view), do: view.result.alice == :running
end

defmodule Fix.Step216.Noisy do
  @moduledoc "handle_info/2 is the one of `use GenServer`."
  use GenServer
  @impl true
  def init(:chosen) do
    if GlaPlus.Model.choose([false, true]), do: send(self(), :unexpected)
    {:ok, 0}
  end

  def init(:always) do
    send(self(), :unexpected)
    {:ok, 0}
  end

  def init(:never), do: {:ok, 0}
end

defmodule Fix.Step216.Worker do
  @moduledoc "Ends with its parent, and has something to do before."
  use GenServer
  @impl true
  def init(parent) do
    Process.flag(:trap_exit, true)
    {:ok, parent}
  end

  @impl true
  def terminate(_reason, parent) do
    send(parent, :ended)
    :ok
  end
end

defmodule Fix.Step216.Pool do
  @moduledoc "A server that starts workers and keeps them in its state."
  use GenServer

  def start_child(pool), do: GenServer.call(pool, :start, :infinity)

  @impl true
  def init(how) do
    if how == :stops, do: Process.flag(:trap_exit, true)
    {:ok, %{how: how, children: %{}}}
  end

  @impl true
  def handle_call(:start, _from, state) do
    {:ok, pid} =
      case state.how do
        :linked -> Agent.start_link(fn -> 0 end)
        :trapping -> GenServer.start_link(Fix.Step216.Worker, self())
        _ -> Agent.start(fn -> 0 end)
      end

    {:reply, pid, %{state | children: Map.put(state.children, pid, true)}}
  end

  @impl true
  def handle_cast(:stop, state), do: {:stop, :shutdown, state}

  @impl true
  def terminate(_reason, %{how: :stops, children: children}) do
    for {pid, _} <- children, do: Agent.stop(pid, :normal, :infinity)
    :ok
  end

  def terminate(_reason, _state), do: :ok

  # Clients.
  def kills(pool) do
    start_child(pool)
    Process.exit(pool, :kill)
    :ok
  end

  def stops(pool) do
    start_child(pool)
    GenServer.cast(pool, :stop)
    :ok
  end

  # (as the documentation of the law has it)
  def children(view, pool) do
    case view.state[pool] do
      %{children: children} -> Map.keys(children)
      nil -> []
    end
  end

  def dead_owner(view),
    do: view.alive.pool == false and match?([{_, true}], view.started)

  # On the BEAM: {is the owner alive, is the worker}
  def real(how, client) do
    {:ok, pool} = GenServer.start(__MODULE__, how)
    ref = Process.monitor(pool)
    pid = start_child(pool)
    worker = Process.monitor(pid)
    {:links, links} = Process.info(pid, :links)
    if client == :kills, do: Process.exit(pool, :kill), else: GenServer.cast(pool, :stop)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)

    # The end of the pool goes to a linked worker as a signal, and nothing
    # says when: its own end is waited for. To one without a link nothing
    # comes after the pool's end: it answers, or has ended before.
    alive =
      if pool in links do
        receive do: ({:DOWN, ^worker, _, _, _} -> false)
      else
        answers?(pid)
      end

    if alive, do: Agent.stop(pid)
    {Process.alive?(pool), alive}
  end

  defp answers?(agent) do
    Agent.get(agent, &(&1 == 0), :infinity)
  catch
    :exit, _ -> false
  end
end

defmodule Fix.Step216.Owner do
  @moduledoc "A process that gives its name up and takes it again."
  use GenServer
  @impl true
  def init(_), do: {:ok, 0}
  @impl true
  def handle_call(:up, _from, s), do: {:reply, Process.register(self(), :owner216), s}
  def handle_call(:down, _from, s), do: {:reply, Process.unregister(:owner216), s}
  def handle_call(:work, _from, s), do: {:reply, :done, s}

  def boss(srv, bob, again?) do
    GenServer.call(srv, :up, :infinity)
    GenServer.call(srv, :down, :infinity)
    send(bob, {:go, self()})
    receive do: (:begun -> :ok)
    if again?, do: GenServer.call(srv, :up, :infinity)
    send(bob, :look)
    :ok
  end

  def bob(srv) do
    boss = receive(do: ({:go, from} -> from))
    GlaPlus.Operation.begin({:ask, :owner216})
    send(boss, :begun)
    receive do: (:look -> :ok)
    pid = Process.whereis(:owner216) || srv
    r = GenServer.call(pid, :work, :infinity)
    GlaPlus.Operation.finish()
    r
  end

  def owners(view), do: for({:owner216, pid} <- view.names, do: {:owner216, pid})
end

defmodule Fix.Step216.Leaves do
  @moduledoc "Messages of an operation, and equal ones that are not."
  alias GlaPlus.Operation

  # The operation takes its timer's message; an equal one of no timer comes.
  def taken do
    Operation.begin(:run)
    Process.send_after(self(), :later, 1)
    receive do: (:later -> :ok)
    send(self(), :later)
    Operation.finish()
    :ok
  end

  # It leaves its timer's message behind an equal one, which it takes.
  def left do
    Operation.begin(:run)
    Process.send_after(self(), :later, 1)
    send(self(), :go)
    wait_for_two()
    Operation.finish()
    :ok
  end

  defp wait_for_two do
    receive do: (:go -> :ok)
    send(self(), :later)
    receive do: (:later -> :ok)
  end

  # Two timers with one message, of which the operation started one and takes
  # the one that comes first.
  def two_timers(before, own) do
    Process.send_after(self(), :tick, before)
    Operation.begin(:run)
    Process.send_after(self(), :tick, own)
    receive do: (:tick -> :ok)
    Operation.finish()
    :ok
  end

  # A reference of the operation in the value of a reply, with an older tag.
  def reply(drop?) do
    tag = make_ref()
    Operation.begin(:run)
    value = make_ref()
    GenServer.reply({self(), tag}, value)
    if drop?, do: receive(do: ({^tag, _} -> :ok))
    Operation.finish()
    :ok
  end

  # One that a function has kept.
  def closure(drop?) do
    Operation.begin(:run)
    value = make_ref()
    send(self(), fn -> value end)
    if drop?, do: receive(do: (f when is_function(f) -> :ok))
    Operation.finish()
    :ok
  end

  def message?(view), do: view.messages.alice != []
  def no_orphan_workers(_view), do: true
end

defmodule Fix.Step216.Nodes do
  @moduledoc "What two nodes see of a timer, a message on its way and a stop."

  # The timer fires, and the link is cut, while the message is on its way.
  def cuts(other) do
    receive do: (:ready -> :ok)
    send(other, :news)
    Process.send_after(self(), :cut, 1)
    receive do: (:cut -> Node.disconnect(node(other)))
    :cut
  end

  def hears(other) do
    Node.monitor(node(other), true)
    send(other, :ready)

    receive do
      :news -> :got
      {:nodedown, _} -> :lost
    end
  end

  # A process of the other node is dead, and this one was told so by another:
  # its timer against the DOWN message.
  def watches(other) do
    pid = receive(do: ({:pid, pid} -> pid))
    ref = Process.monitor(pid)
    send(other, :go)
    receive do: (:dead -> :ok)
    Process.send_after(self(), :late, 1)

    receive do
      {:DOWN, ^ref, _, _, _} -> :down
      :late -> :timer
    end
  end

  def kills(other), do: kill(spawn(__MODULE__, :rests, []), other)

  def kills_linked(other) do
    pid = spawn(__MODULE__, :linked, [self()])
    receive do: ({:ready, ^pid} -> kill(pid, other))
  end

  defp kill(pid, other) do
    send(other, {:pid, pid})
    receive do: (:go -> Process.exit(pid, :shutdown))
    gone(pid)
    send(other, :dead)
    :killed
  end

  # A timer that is started when the death of a process is known.
  def after_death(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    gone(pid)
    Process.send_after(self(), :late, 1)

    receive do
      {:DOWN, ^ref, _, _, _} -> :down
      :late -> :timer
    end
  end

  defp gone(pid), do: if(Process.alive?(pid), do: gone(pid), else: :ok)

  # (for the BEAM: a process whose end takes a while, for it has many links)
  def linked(to) do
    for _ <- 1..60_000, do: spawn_link(__MODULE__, :traps, [])
    send(to, {:ready, self()})
    rests()
  end

  def traps do
    Process.flag(:trap_exit, true)
    rests()
  end

  def rests, do: receive(do: (:never -> :ok))
  def park(_other), do: rests()
  def results(view), do: {view.result.alice, view.result.bob}

  # The node of `other` stops: what its caller sees right after that, and after
  # it was told.
  def stops(other) do
    name = node(other)
    :ok = GlaPlus.Node.stop(name)
    {name in Node.list(), Process.send(other, :news, [:noconnect])}
  end

  def stops_told(other) do
    name = node(other)
    Node.monitor(name, true)
    :ok = GlaPlus.Node.stop(name)
    receive do: ({:nodedown, ^name} -> :ok)
    {name in Node.list(), Process.send(other, :news, [:noconnect])}
  end
end
