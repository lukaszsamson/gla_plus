defmodule Fix.ReplayControls.Server do
  use GenServer
  def init(owner), do: {:ok, owner}
  def handle_call(:get, _, s), do: {:reply, :got, s}
  def terminate(_reason, _s), do: :ok
end

defmodule Fix.ReplayControls do
  @moduledoc false
  @compile {:no_warn_undefined, GlaPlus.Node}

  def not_this(view, who, value), do: Map.get(view.result, who) != {:ok, value}

  def not_both(view, a, b),
    do: not (view.result[:alice] == {:ok, a} and view.result[:bob] == {:ok, b})

  def idle(_), do: :ok

  # ---- a name of `registered:` on a node that starts again

  def asks_name(bob) do
    :ok = GlaPlus.Node.stop(node(bob))
    :ok = GlaPlus.Node.start(node(bob))
    send({:bob2, node(bob)}, {:ask, self()})
    receive do: ({:answer, pid} -> pid != bob)
  end

  def answers(_alice) do
    receive do: ({:ask, from} -> send(from, {:answer, self()}))
    :ok
  end

  # ---- a message to the process of the node's earlier start

  def stale(bob) do
    :ok = GlaPlus.Node.stop(node(bob))
    :ok = GlaPlus.Node.start(node(bob))
    pid = receive do: ({:hello, pid} -> pid)
    send(bob, :stale)
    send(pid, :fresh)
    ref = Process.monitor(bob)
    receive do: ({:DOWN, ^ref, :process, _, why} -> why)
  end

  def greets(alice) do
    send(alice, {:hello, self()})
    receive do: (m -> m)
  end

  # ---- two callers ask both lock servers for one resource

  def grab(peer) do
    :global.set_lock({:res, self()}, [node(), node(peer)], 0)
  end

  # ---- the holder's connection ends; a process of the server's node asks

  def hold_remote(peer) do
    true = :global.set_lock({:res, self()}, [node(peer)], 0)
    send(peer, :held)
    :ok
  end

  def cut_then_ask(peer) do
    receive do: (:held -> :ok)
    true = Node.disconnect(node(peer))
    :global.set_lock({:res, self()}, [node()], 0)
  end

  # ---- a lock that is asked for again

  def hold_local(peer) do
    true = :global.set_lock({:res, self()}, [node()], 0)
    send(peer, :held)
    :ok
  end

  def retry(peer) do
    receive do: (:held -> :ok)
    :global.set_lock({:res, self()}, [node(peer)], 1)
  end

  # ---- a stop inside one node of two

  def local_stop(_peer) do
    {:ok, pid} = GenServer.start(Fix.ReplayControls.Server, self())
    GenServer.stop(pid, :normal)
  end

  # ---- pg: a member seen from another node, and the connection ends

  def owner(peer) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    send(peer, :ready)
    :ok
  end

  def reader_cut(peer) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:ready -> :ok)
    first = :pg.get_members(:team, :workers)
    true = Node.disconnect(node(peer))
    second = :pg.get_members(:team, :workers)
    {first == [peer], second == [peer]}
  end

  # (a join is a call to the scope, which handles what it has first)
  def reader_joins(peer) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:ready -> :ok)
    first = :pg.get_members(:team, :workers)
    true = Node.disconnect(node(peer))
    :ok = :pg.join(:team, :others, self())
    second = :pg.get_members(:team, :workers)
    {first == [peer], second == [peer]}
  end

  # ---- pg: a join that is on the connection before a message

  def publishes_twice(peer) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :first, self())
    send(peer, :one)
    receive do: (:seen -> :ok)
    :ok = :pg.join(:team, :second, self())
    send(peer, :two)
    :ok
  end

  def listens(peer) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:one -> :ok)
    first = :pg.get_members(:team, :first)
    send(peer, :seen)
    receive do: (:two -> :ok)
    {first == [peer], :pg.get_members(:team, :second) == [peer]}
  end

  def listens_joins(peer) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:one -> :ok)
    first = :pg.get_members(:team, :first)
    send(peer, :seen)
    receive do: (:two -> :ok)
    :ok = :pg.join(:team, :mine, self())
    {first == [peer], :pg.get_members(:team, :second) == [peer]}
  end

  # ---- a stub of the clock, and :erpc, which reads the clock itself

  def timed(bob) do
    now = :erlang.monotonic_time()
    [ok: site] = :erpc.multicall([node(bob)], :erlang, :node, [], 5_000)
    receive do: ({:read, ^now} -> {now, site == node(bob)})
  end

  def ticks do
    send(self(), {:read, 7})
    7
  end
end

# A stub in place of the timer of a child's shutdown, which OTP's
# supervisor starts: the model runs the supervisor from its source, and
# replaces the call there too.
defmodule Fix.ReplayControls.Timer do
  def no_timer(_time, _pid, _message), do: make_ref()
end
