# The clients of the Horde.Registry scenarios. The same functions run in the model and on
# two real nodes. The registry is :reg on both nodes.
defmodule HC.Reg do
  @compile {:no_warn_undefined, [Horde.Registry, Horde.Cluster, Horde.NodeListener, DeltaCrdt]}

  # names that Horde makes at run time, and functions it calls through apply/3
  def atoms,
    do: [
      :"Elixir.reg.NodeListener",
      :pids_reg,
      :keys_reg,
      :members_reg,
      :"reg.Crdt",
      :"reg.Supervisor"
    ]

  def callbacks,
    do: [
      {DeltaCrdt.AWLWWMap, :join_or_maps},
      {DeltaCrdt.AWLWWMap, :join_dot_sets},
      {DeltaCrdt.AWLWWMap, :add},
      {DeltaCrdt.AWLWWMap, :remove},
      {DeltaCrdt.CausalCrdt, :start_link},
      {DeltaCrdt, :start_link},
      {Horde.RegistryImpl, :start_link},
      {Horde.RegistryImpl, :on_diffs}
    ]

  # ---- what a driver does

  # Starts the replica of this node. The members are named from the start.
  def start(peer) do
    members = [{:reg, node()}, {:reg, node(peer)}]
    {:ok, _} = Horde.Registry.start_link(keys: :unique, name: :reg, members: members)
    settle()
  end

  # what the CRDT has told the registry so far is in the tables
  def settle do
    _ = DeltaCrdt.to_map(:"reg.Crdt")
    _ = Horde.Cluster.members(:reg)
    :ok
  end

  # what the timer of the CRDT does every 300 ms
  def sync, do: send(:"reg.Crdt", :sync)

  def tell(pid, what), do: send(pid, {:hc, what})
  def wait(what), do: receive(do: ({:hc, ^what} -> :ok))

  # alice starts first, then bob; both go on when both replicas are there
  def up_first(bob) do
    start(bob)
    tell(bob, :up)
    wait(:up)
  end

  def up_second(alice) do
    wait(:up)
    start(alice)
    tell(alice, :up)
  end

  # ---- two replicas that have been up for a while (HC.WarmCrdt, HC.WarmReg)

  def warm(more \\ []) do
    members = [{:left, {:member, {:reg, :left}}, 1}, {:left, {:member, {:reg, :right}}, 1}]
    on_diffs = {Horde.RegistryImpl, :on_diffs, [:reg]}
    {:ok, _} = HC.WarmCrdt.start_link({:"reg.Crdt", on_diffs, members ++ more})
    {:ok, _} = GenServer.start_link(HC.WarmReg, :reg, name: :reg)
    :ok
  end

  # One replica after the other, so that the start is not explored in every
  # order. Then a turn of the sync on each side: the CRDTs monitor each other.
  def warm_first(second) do
    warm()
    tell(second, :up)
    wait(:up)
    turn()
  end

  def warm_second(first) do
    wait(:up)
    warm()
    tell(first, :up)
    Process.sleep(200)
    turn()
  end

  # One turn of the periodic sync here, and time for everything it causes. The
  # clock is quiet: a sleep is over when no process has anything left to do.
  def turn do
    sync()
    Process.sleep(100)
  end

  def found(key) do
    case Horde.Registry.lookup(:reg, key) do
      [] -> nil
      [{pid, value}] -> {pid, value}
    end
  end

  # ---- the scenarios. alice (left) and bob (right) start the replicas and do the turns
  # of the sync; the others only register, on the node where they are. alice goes on when bob is idle.

  def ready(bob) do
    warm_first(bob)
    Process.sleep(1000)
  end

  # P1: the replicas, one turn on each side, nothing else
  def idle_first(bob), do: ready(bob)
  def idle_second(alice), do: warm_second(alice)

  # P2: ann (left) and ben (right) register :k; when both have it, a turn on each side.
  def conflict_first(bob, holders) do
    ready(bob)
    for p <- holders, do: tell(p, :go)
    Process.sleep(500)
    tell(bob, :go)
    turn()
    Process.sleep(500)
    found(:k)
  end

  # P4: as P2, but first the turn of the right side, whose registration wins, and at that
  # moment ann, who is about to lose, changes the value of hers. Then the turn of the left.
  def update_first(bob, [ann, _] = holders) do
    ready(bob)
    for p <- holders, do: tell(p, :go)
    Process.sleep(500)
    tell(bob, :go)
    tell(ann, :update)
    Process.sleep(500)
    turn()
    found(:k)
  end

  # P3: as P2, with the turns of the sync while they register, and one more afterwards
  def race_first(bob, holders) do
    ready(bob)
    tell(bob, :go)
    for p <- holders, do: tell(p, :go)
    turns(2)
    found(:k)
  end

  # P4 the other way round, for WINNER=left: ben (right) loses and changes his value
  def update_first_left(bob, [_, ben] = holders) do
    ready(bob)
    for p <- holders, do: tell(p, :go)
    Process.sleep(500)
    tell(ben, :update)
    turn()
    Process.sleep(500)
    tell(bob, :go)
    Process.sleep(500)
    found(:k)
  end

  # P47, P48: P3 in two parts: one turn of one side while they register, and afterwards one
  # turn on each side, the left one first
  def race_one_first(bob, holders, side) do
    ready(bob)
    if side == :right, do: tell(bob, :go)
    for p <- holders, do: tell(p, :go)
    if side == :left, do: turn()
    Process.sleep(500)
    turn()
    Process.sleep(500)
    tell(bob, :go)
    Process.sleep(500)
    found(:k)
  end

  def race_one_second(alice, turns) do
    warm_second(alice)
    for _ <- 1..turns, do: wait(:go) && turn()
    Process.sleep(1000)
    found(:k)
  end

  # `turns` turns of the sync after the word, whatever else goes on
  def turns_second(alice, turns) do
    warm_second(alice)
    wait(:go)
    turns(turns)
    Process.sleep(1000)
    found(:k)
  end

  def turns(n), do: for(_ <- 1..n, do: turn()) && :ok

  def register(value) do
    wait(:go)
    {:ok, _} = Horde.Registry.register(:reg, :k, value)
    :registered
  end

  def register_and_update(value) do
    register(value)
    settle()
    wait(:update)
    Horde.Registry.update_value(:reg, :k, &{:new, &1})
    :registered
  end

  # P5, P6: ann registers :k, both replicas know; ann gives it up and amy (left too) takes it.
  # `between`: turns of the sync between the two
  def handover_first(bob, ann, amy, between) do
    ready(bob)
    tell(ann, :go)
    wait(:done)
    turn()
    {_, :a} = found(:k)
    tell(ann, :leave)
    wait(:done)
    if between > 0, do: turns(between)
    tell(amy, :go)
    wait(:done)
    turn()
    tell(bob, :go)
    found(:k)
  end

  def register_and_leave(alice) do
    register(:a)
    settle()
    tell(alice, :done)
    wait(:leave)
    :ok = Horde.Registry.unregister(:reg, :k)
    tell(alice, :done)
    :left
  end

  def register_and_stay(alice, value) do
    register(value)
    settle()
    tell(alice, :done)
    :registered
  end

  # P7: ann has :k; amy, who has never had it, unregisters it
  def foreign_first(bob, ann, amy) do
    ready(bob)
    tell(ann, :go)
    wait(:done)
    tell(amy, :go)
    wait(:done)
    turn()
    tell(bob, :go)
    found(:k)
  end

  def unregister(alice) do
    wait(:go)
    :ok = Horde.Registry.unregister(:reg, :k)
    settle()
    tell(alice, :done)
    :unregistered
  end

  # P8: ann, known on both nodes, is killed
  def death_first(bob, ann) do
    ready(bob)
    tell(ann, :go)
    wait(:done)
    turn()
    tell(bob, :look)
    wait(:seen)
    Process.exit(ann, :kill)
    # (a turn at once can come before the registry has handled the exit; the next one, 300 ms
    # later, brings it)
    Process.sleep(100)
    turn()
    tell(bob, :go)
    {found(:k), Horde.Registry.count(:reg)}
  end

  def death_second(alice) do
    warm_second(alice)
    wait(:look)
    {_, :a} = found(:k)
    tell(alice, :seen)
    wait(:go)
    Process.sleep(100)
    {found(:k), Horde.Registry.count(:reg)}
  end

  # P9: both nodes know ben (right); the right node stops
  def down_first(bob, ben) do
    ready(bob)
    tell(ben, :go)
    wait(:done)
    tell(bob, :go)
    wait(:done)
    # (found/1 asks the node of the owner by :erpc)
    {_, :b} = found(:k)
    :ok = GlaPlus.Node.stop(node(bob))
    Process.sleep(100)
    before = {found(:k), Horde.Registry.count(:reg)}
    {:ok, _} = Horde.Registry.register(:reg, :k, :a)
    settle()
    {before, found(:k)}
  end

  def down_second(alice) do
    warm_second(alice)
    wait(:go)
    turn()
    tell(alice, :done)
    Process.sleep(:infinity)
  end

  # P10: the nodes are cut, ann and ben register :k, the nodes are connected again.
  # A sleep lasts until nobody on either node has anything left to do.
  def cut_first(bob, ann) do
    ready(bob)
    true = Node.disconnect(node(bob))
    tell(ann, :go)
    Process.sleep(500)
    alone = found(:k)
    true = Node.connect(node(bob))
    # one side after the other
    turn()
    tell(bob, :go)
    Process.sleep(500)
    {alone, found(:k)}
  end

  def cut_second(alice) do
    warm_second(alice)
    wait(:go)
    turn()
    Process.sleep(500)
    found(:k)
  end

  def register_when_cut(alice, value) do
    true = Node.monitor(node(alice), true)
    receive do: ({:nodedown, _} -> :ok)
    {:ok, _} = Horde.Registry.register(:reg, :k, value)
    :registered
  end

  # P11: members: :auto, that is, a Horde.NodeListener on each node. ann (left) is known on
  # both nodes; a cut, and the nodes are connected again; a turn on each side, twice
  def listen do
    {:ok, _} = Horde.NodeListener.start_link(:reg)
    :ok
  end

  def auto_first(bob, ann) do
    ready(bob)
    listen()
    tell(bob, :listen)
    tell(ann, :go)
    wait(:done)
    Process.sleep(100)
    turn()
    {_, :a} = found(:k)
    true = Node.disconnect(node(bob))
    Process.sleep(500)
    {_, :a} = found(:k)
    true = Node.connect(node(bob))
    Process.sleep(500)

    for _ <- 1..2 do
      turn()
      tell(bob, :go)
      Process.sleep(500)
    end

    found(:k)
  end

  def auto_second(alice) do
    warm_second(alice)
    wait(:listen)
    listen()
    for _ <- 1..2, do: wait(:go) && turn()
    Process.sleep(1000)
    found(:k)
  end

  # P12, P13: the real start, Horde.Registry.start_link/1 with its supervisor: one replica,
  # whose peer is not there; two
  def start_one(bob) do
    start(bob)
    {:ok, _} = Horde.Registry.register(:reg, :k, :v)
    settle()
    found(:k)
  end

  def nothing(_), do: :ok

  # P44, P45: P13 in two phases. The first replica starts, with nobody to talk to; then the
  # second one starts really, beside a first one that begins in the state it had at that end (what
  # warm/0 gives). Then a turn on each side, and a name of each side is found on the other.
  def start_alone(bob), do: start(bob)
  def warm_alone(_bob), do: warm()

  # P51: only the second start, and time for everything that it causes
  def join_first(bob) do
    warm()
    tell(bob, :up)
    wait(:up)
    Process.sleep(1000)
  end

  def join_second(alice) do
    wait(:up)
    start(alice)
    tell(alice, :up)
    Process.sleep(1000)
  end

  def beside_first(bob) do
    warm()
    tell(bob, :up)
    wait(:up)
    Process.sleep(500)
    turn()
    tell(bob, :go)
    Process.sleep(500)
    {:ok, _} = Horde.Registry.register(:reg, :k, :a)
    settle()
    turn()
    found(:k)
  end

  def beside_second(alice) do
    wait(:up)
    start(alice)
    tell(alice, :up)
    wait(:go)
    turn()
    Process.sleep(1000)
    found(:k)
  end

  # ---- laws, asked when a run has ended

  # One of the two holders is alive, and it is the one that both nodes find.
  def one_owner(view, one, two) do
    case {view.alive[one], view.alive[two]} do
      {true, false} -> found_by_both?(view, one)
      {false, true} -> found_by_both?(view, two)
      _ -> false
    end
  end

  # the loser was told as Horde documents it, and the winner was named
  def loser_told(view, one, two) do
    {loser, winner} = if view.alive[one], do: {two, one}, else: {one, two}
    winner = view.pids[winner]
    match?({:exit, {:name_conflict, {:k, _}, :reg, ^winner}}, view.result[loser])
  end

  # ... or, when one of the two came later and the other was known on its node by then, register/3
  # said so (HC.Reg.register/1 raises)
  def loser_told_or_refused(view, one, two) do
    winner = view.pids[if(view.alive[one], do: one, else: two)]

    loser_told(view, one, two) or
      match?(
        {:exit, {{:badmatch, {:error, {:already_registered, ^winner}}}, _}},
        view.result[if(view.alive[one], do: two, else: one)]
      )
  end

  # nobody but `who` was ended, and both nodes find `owner`
  def all_live(view, names), do: Enum.all?(names, fn n -> view.alive[n] end)

  def found_by_both?(view, owner) do
    pid = view.pids[owner]

    match?({:ok, {^pid, _}}, last(view.result.alice)) and
      match?({:ok, {^pid, _}}, last(view.result.bob))
  end

  # what a driver found after the last turn
  defp last({:ok, {{_, _} = _earlier, {_, _} = found}}), do: {:ok, found}
  defp last({:ok, {nil, {_, _} = found}}), do: {:ok, found}
  defp last(result), do: result

  def ends(view), do: view.result
end

# A replica that has been up for a while. Starting two replicas and joining them is itself a
# large search, so most scenarios begin after it: init/1 gives the state (and the ETS rows)
# that the two servers of a replica have when both are members and both CRDTs are in sync.
# Everything after init/1 is Horde's and DeltaCrdt's own code. beam/warm.exs compares these
# states with those of two real replicas: there both nodes have written each member.
defmodule HC.WarmCrdt do
  use GenServer
  alias DeltaCrdt.{AWLWWMap, CausalCrdt}

  def start_link({name, _, _} = arg), do: GenServer.start_link(__MODULE__, arg, name: name)

  @impl true
  def init({name, on_diffs, entries}) do
    Process.flag(:trap_exit, true)

    # each entry was written by one node, in the order of the list
    {value, dots} =
      Enum.reduce(entries, {%{}, %{}}, fn {writer, key, val}, {value, dots} ->
        n = Map.get(dots, {writer, 1}, 0) + 1
        element = %{{val, 0} => MapSet.new([{{writer, 1}, n}])}
        {Map.put(value, key, element), Map.put(dots, {writer, 1}, n)}
      end)

    merkle = Enum.reduce(value, MerkleMap.new(), fn {k, v}, mm -> MerkleMap.put(mm, k, v) end)
    # the id of this replica is drawn
    1 = Process.put(:hc_ids, 1) || 1

    {:ok,
     struct(CausalCrdt,
       node_id: {node(), 1},
       name: name,
       on_diffs: on_diffs,
       crdt_module: AWLWWMap,
       crdt_state: struct(AWLWWMap, value: value, dots: dots),
       merkle_map: merkle,
       neighbours: MapSet.new(for n <- [:left, :right], n != node(), do: {name, n}),
       sync_interval: 300,
       max_sync_size: :infinite
     )}
  end

  @impl true
  defdelegate handle_info(message, state), to: CausalCrdt
  @impl true
  defdelegate handle_call(request, from, state), to: CausalCrdt
  @impl true
  defdelegate terminate(reason, state), to: CausalCrdt
end

defmodule HC.WarmReg do
  use GenServer
  alias Horde.RegistryImpl

  @impl true
  def init(name) do
    {:ok, state} = RegistryImpl.init(name: name)
    members = for n <- [:left, :right], do: {name, n}
    for m <- members, do: :ets.insert(:members_reg, {m, 1})
    {:ok, %{state | members: MapSet.new(members), nodes: MapSet.new([:left, :right])}}
  end

  @impl true
  defdelegate handle_info(message, state), to: RegistryImpl
  @impl true
  defdelegate handle_call(request, from, state), to: RegistryImpl
end
