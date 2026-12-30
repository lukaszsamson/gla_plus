# Horde.Registry and Horde.DynamicSupervisor in one model: a child that has a name.
#
# HC.Named is the child of Horde's guide on eventual consistency: a name in the registry,
# :ignore when the name is taken, and a normal end when it loses a conflict. The guide has
# `name: {:via, Horde.Registry, {:reg, :n}}`. Here that is written out: the look for the name in the
# process that starts the child, then the registration by the child itself, before init/1
# returns.
defmodule HC.Named do
  use GenServer

  # (the first argument is the node for HC.Place)
  def start_link(prefer) do
    case Horde.Registry.lookup(:reg, :n) do
      [{_pid, _}] -> :ignore
      [] -> GenServer.start_link(__MODULE__, prefer)
    end
  end

  def spec(prefer) do
    %{
      id: {:tmp, 1},
      start: {__MODULE__, :start_link, [prefer]},
      restart: :transient,
      shutdown: 5000,
      type: :worker,
      modules: [__MODULE__]
    }
  end

  @impl true
  def init(prefer) do
    Process.flag(:trap_exit, true)

    case Horde.Registry.register(:reg, :n, nil) do
      {:ok, _} -> {:ok, prefer}
      {:error, {:already_registered, _}} -> :ignore
    end
  end

  @impl true
  def handle_info({:EXIT, _from, {:name_conflict, _, _, _}}, s), do: {:stop, :normal, s}
  def handle_info({:EXIT, _from, reason}, s), do: {:stop, reason, s}
end

defmodule HC.Both do
  import HC.Reg, only: [tell: 2, wait: 1]

  def callbacks, do: [{HC.Named, :start_link}]

  # ---- both servers of both kinds, as in HC.Reg and HC.Sup; one replica after the other
  def ready(bob) do
    HC.Reg.warm()
    HC.Sup.warm()
    tell(bob, :up)
    wait(:up)
    HC.Reg.turn()
    HC.Sup.join()
    tell(bob, :join)
    Process.sleep(1000)
  end

  # bob does a turn of the sync when alice says so, `n` in all
  def second(alice, n) do
    wait(:up)
    HC.Reg.warm()
    HC.Sup.warm()
    tell(alice, :up)
    Process.sleep(200)
    HC.Reg.turn()
    wait(:join)
    HC.Sup.join()
    for _ <- 1..n//1, do: turn(receive(do: ({:hc, {:turn, which}} -> which)))
    :ok
  end

  def turn(:reg), do: HC.Reg.turn()
  def turn(:sup), do: HC.Sup.turn()

  # one turn of one CRDT on one side, and everything that follows from it
  def turns(_bob, []), do: :ok

  def turns(bob, [{:left, which} | rest]) do
    turn(which)
    Process.sleep(500)
    turns(bob, rest)
  end

  def turns(bob, [{:right, which} | rest]) do
    tell(bob, {:turn, which})
    Process.sleep(500)
    turns(bob, rest)
  end

  def start_child(bob, side) do
    {:ok, pid} = Horde.DynamicSupervisor.start_child(:sup, HC.Named.spec(side))
    Process.sleep(500)
    turns(bob, [{side, :reg}, {side, :sup}])
    pid
  end

  # P40: the child's node stops. {children afterwards, the first one is among them}
  def down_first(bob) do
    ready(bob)
    old = start_child(bob, :right)
    :ok = GlaPlus.Node.stop(node(bob))
    Process.sleep(1000)
    now = HC.Sup.running()
    {length(now), old in now}
  end

  # P41-P43: a cut, the nodes are connected again, and the turns of the sync in the order
  # `order`. {children during the cut on the left, children afterwards}
  def cut_first(bob, side, order) do
    ready(bob)
    start_child(bob, side)
    true = Node.disconnect(node(bob))
    Process.sleep(500)
    during = length(HC.Sup.running())
    true = Node.connect(node(bob))
    turns(bob, order)
    {during, length(HC.Sup.running())}
  end

  # one child is left, as Horde documents it
  def one_left(view), do: match?({:ok, {_during, 1}}, view.result.alice)
end
