# Horde's distribution strategy is an option of the supervisor. This one asks the child:
# the first argument of its start function names the node it prefers.
defmodule HC.Place do
  def choose_node(%{start: {_, _, [prefer | _]}}, members) do
    alive = for %{status: :alive, name: {_, node}} = m <- members, do: {node, m}

    case {List.keyfind(alive, prefer, 0), Enum.sort(alive)} do
      {{_, member}, _} -> {:ok, member}
      {nil, [{_, member} | _]} -> {:ok, member}
      {nil, []} -> {:error, :no_alive_nodes}
    end
  end

  def has_quorum?(_members), do: true
end

defmodule HC.Worker do
  # a child that does nothing until it is told to end
  def start_link(_prefer), do: {:ok, spawn_link(&idle/0)}

  # a child that is there already
  def adopt(_prefer, pid) do
    Process.link(pid)
    {:ok, pid}
  end

  def start_and_tell(prefer, who) do
    HC.Reg.tell(who, :starting)
    start_link(prefer)
  end

  def spec(prefer, restart \\ :permanent) do
    %{
      id: {:tmp, 1},
      start: {__MODULE__, :start_link, [prefer]},
      restart: restart,
      shutdown: :brutal_kill,
      type: :worker,
      modules: [__MODULE__]
    }
  end

  def idle, do: receive(do: (:stop -> :ok))
end

# The server of a Horde.DynamicSupervisor that has been up for a while: both members are
# known and alive. As HC.WarmReg; the monitors of the members are made by Horde's own code,
# when the driver calls Horde.Cluster.set_members/2 with the same members.
defmodule HC.WarmSup do
  use GenServer
  alias Horde.DynamicSupervisorImpl, as: Impl
  alias Horde.DynamicSupervisor.Member

  # {name, {spec, pid}}: with the entry of a child that runs on the right
  def start_link({name, _} = arg), do: GenServer.start_link(__MODULE__, arg, name: name)
  def start_link(name), do: GenServer.start_link(__MODULE__, name, name: name)

  @impl true
  def init({name, {spec, pid}}) do
    {:ok, s} = init(name)
    :ets.insert(s.processes_by_id, {spec.id, {{name, :right}, spec, pid}})
    :ets.insert(s.process_pid_to_id, {pid, spec.id})
    {:ok, %{s | local_process_count: if(node() == :right, do: 1, else: 0)}}
  end

  def init(name) do
    Process.flag(:trap_exit, true)
    members = for n <- [:left, :right], do: {name, n}

    {:ok,
     struct(Impl,
       name: name,
       members: Map.new(members, &{&1, 1}),
       members_info: Map.new(members, &{&1, struct(Member, name: &1, status: :alive)}),
       processes_by_id: Horde.TableUtils.new_table(:processes_by_id),
       process_pid_to_id: Horde.TableUtils.new_table(:process_pid_to_id),
       supervisor_options: [name: name, process_redistribution: :passive],
       distribution_strategy: HC.Place
     )}
  end

  @impl true
  defdelegate handle_info(message, state), to: Impl
  @impl true
  defdelegate handle_call(request, from, state), to: Impl
  @impl true
  defdelegate handle_cast(request, state), to: Impl
end

defmodule HC.Sup do
  @compile {:no_warn_undefined,
            [
              Horde.DynamicSupervisor,
              Horde.Cluster,
              Horde.ProcessesSupervisor,
              Horde.SignalShutdown
            ]}
  import HC.Reg, only: [tell: 2, wait: 1]

  def atoms, do: [:"sup.Crdt", :"sup.Supervisor", :"sup.ProcessesSupervisor"]

  def callbacks,
    do: [
      {DeltaCrdt.AWLWWMap, :join_or_maps},
      {DeltaCrdt.AWLWWMap, :join_dot_sets},
      {DeltaCrdt.AWLWWMap, :add},
      {DeltaCrdt.AWLWWMap, :remove},
      {Horde.DynamicSupervisorImpl, :on_diffs},
      {HC.Place, :choose_node},
      {HC.Place, :has_quorum?},
      {HC.Worker, :start_link},
      {HC.Worker, :start_and_tell},
      {HC.Worker, :adopt},
      {HC.WarmCrdt, :start_link},
      {HC.WarmSup, :start_link},
      {Horde.ProcessesSupervisor, :start_link}
    ]

  def members, do: for(n <- [:left, :right], do: {:sup, n})

  def crdt do
    info = fn n -> struct(Horde.DynamicSupervisor.Member, name: {:sup, n}, status: :alive) end

    entries = [
      {:left, {:member, {:sup, :left}}, 1},
      {:left, {:member, {:sup, :right}}, 1},
      {:left, {:member_node_info, {:sup, :left}}, info.(:left)},
      {:right, {:member_node_info, {:sup, :right}}, info.(:right)}
    ]

    {:"sup.Crdt", {Horde.DynamicSupervisorImpl, :on_diffs, [:sup]}, entries}
  end

  # what Horde.DynamicSupervisor.init/1 gives its Horde.ProcessesSupervisor (shutdown: and
  # type: go on to GenServer.start_link/3 and mean nothing there)
  def processes do
    [
      shutdown: :infinity,
      root_name: :sup,
      type: :supervisor,
      name: :"sup.ProcessesSupervisor",
      extra_arguments: [],
      strategy: :one_for_one,
      max_children: :infinity,
      max_restarts: 3,
      max_seconds: 5
    ]
  end

  def warm do
    {:ok, _} = HC.WarmCrdt.start_link(crdt())
    {:ok, _} = HC.WarmSup.start_link(:sup)
    {:ok, _} = Horde.ProcessesSupervisor.start_link(processes())
    :ok
  end

  def turn do
    send(:"sup.Crdt", :sync)
    Process.sleep(100)
  end

  def turns(n), do: for(_ <- 1..n, do: turn()) && :ok

  def join do
    :ok = Horde.Cluster.set_members(:sup, members())
    Process.sleep(100)
  end

  # one replica after the other, as in HC.Reg
  def ready(bob) do
    warm()
    tell(bob, :up)
    wait(:up)
    join()
    tell(bob, :join)
    Process.sleep(1000)
  end

  def warm_second(alice) do
    wait(:up)
    warm()
    tell(alice, :up)
    wait(:join)
    join()
  end

  # ---- what is seen from here
  # the children that run, on all nodes that answer
  def running do
    for {_, pid, _, _} <- Horde.DynamicSupervisor.which_children(:sup), do: pid
  end

  # rows of the two tables of this replica: children by id, children by pid
  def rows do
    state = :sys.get_state(:sup)
    {:ets.info(state.processes_by_id, :size), :ets.info(state.process_pid_to_id, :size)}
  end

  # ---- P20: the replicas, and nothing else
  def idle_first(bob) do
    ready(bob)
    rows()
  end

  def idle_second(alice) do
    warm_second(alice)
    :ok
  end

  # P21, P22: alice starts a child that belongs to the node `prefer`, and terminates it.
  # A sleep lasts until nobody has anything left to do.
  def terminate_first(bob, prefer) do
    ready(bob)
    {:ok, pid} = start_child(prefer)
    known(bob, prefer)
    [^pid] = running()
    before = {node(pid), rows()}
    done = Horde.DynamicSupervisor.terminate_child(:sup, pid)
    Process.sleep(500)
    known(bob, prefer)
    {before, done, running(), rows()}
  end

  def start_child(prefer) do
    result = Horde.DynamicSupervisor.start_child(:sup, HC.Worker.spec(prefer))
    Process.sleep(500)
    result
  end

  # what the replica of a node has written gets to the other one
  def known(_bob, :left), do: turn()

  def known(bob, :right) do
    tell(bob, :go)
    Process.sleep(500)
  end

  # n times: a turn of the sync when alice says so; then the rows of this replica
  def turns_second(alice, n) do
    warm_second(alice)
    for _ <- 1..n//1, do: wait(:go) && turn()
    Process.sleep(3000)
    rows()
  end

  # ---- P23: the node of the child stops
  def down_first(bob) do
    ready(bob)
    {:ok, old} = start_child(:right)
    known(bob, :right)
    :ok = GlaPlus.Node.stop(node(bob))
    Process.sleep(500)
    now = running()
    {length(now), old in now, rows()}
  end

  # ---- P24, P29: the child runs on the right node; a cut, and the nodes are connected again.
  # {children during the cut (seen from the left), children after it, the first one is
  # among them, what terminate_child says to each, children left}
  def cut_first(bob) do
    ready(bob)
    {:ok, pid} = start_child(:right)
    known(bob, :right)
    true = Node.disconnect(node(bob))
    Process.sleep(500)
    during = length(running())
    true = Node.connect(node(bob))
    # two turns on each side
    turn()
    known(bob, :right)
    turn()
    known(bob, :right)
    now = running()
    stopped = for p <- now, do: Horde.DynamicSupervisor.terminate_child(:sup, p)
    Process.sleep(500)
    {during, length(now), pid in now, stopped, length(running())}
  end

  # ---- P33, P34: a cut as in P24, and nothing is terminated afterwards. The first turns of
  # the sync are those of the side `first`. {children during the cut, children after it}
  def cut_only_first(bob, first) do
    ready(bob)
    {:ok, _} = start_child(:right)
    known(bob, :right)
    true = Node.disconnect(node(bob))
    Process.sleep(500)
    during = length(running())
    true = Node.connect(node(bob))
    second = if first == :left, do: :right, else: :left
    for side <- [first, second, first, second], do: known(bob, side)
    {during, length(running())}
  end

  # ---- P28: the child runs on the right; that replica is stopped, as Horde.DynamicSupervisor.stop/1
  # does it. There the servers are children of a supervisor, with the order, the shutdown
  # times and the Horde.SignalShutdown of Horde.DynamicSupervisor.init/1. The telemetry
  # poller is left out.
  def tree do
    children = [
      %{id: :crdt, start: {HC.WarmCrdt, :start_link, [crdt()]}, shutdown: 30_000},
      %{id: :sup, start: {HC.WarmSup, :start_link, [:sup]}},
      %{
        id: :processes,
        start: {Horde.ProcessesSupervisor, :start_link, [processes()]},
        type: :supervisor
      },
      {Horde.SignalShutdown, signal_to: [:sup]}
    ]

    {:ok, _} =
      Supervisor.start_link(children,
        strategy: :one_for_all,
        max_restarts: 0,
        name: :"sup.Supervisor"
      )
  end

  def stop_first(bob) do
    ready(bob)
    {:ok, old} = start_child(:right)
    known(bob, :right)
    tell(bob, :stop)
    Process.sleep(1000)
    now = running()
    {length(now), old in now}
  end

  def stop_second(alice) do
    wait(:up)
    tree()
    tell(alice, :up)
    wait(:join)
    join()
    wait(:go)
    turn()
    wait(:stop)
    Horde.DynamicSupervisor.stop(:sup)
  end

  # P28 in two phases (sup_stop_warm): the start of the child and the first sync are left out.
  # The replicas begin with the child: it runs under the right one's
  # Horde.ProcessesSupervisor, and both have its entry, in the tables and in the CRDT.
  # (sup_with_child has the states at the end of the first phase, to compare)
  def with_child(pid) do
    child = {:process, {:right, 7}}
    spec = %{HC.Worker.spec(:right) | id: {:right, 7}}
    {name, on_diffs, entries} = crdt()
    {{name, on_diffs, entries ++ [{:right, child, {{:sup, :right}, spec, pid}}]}, {spec, pid}}
  end

  def tree_with_child do
    # (the supervisor starts its children in this order; the child, which its last one
    # starts, is in the entries of the first: the child is made before, and handed over)
    pid = spawn(HC.Worker, :idle, [])
    {crdt, row} = with_child(pid)

    children = [
      %{id: :crdt, start: {HC.WarmCrdt, :start_link, [crdt]}, shutdown: 30_000},
      %{id: :sup, start: {HC.WarmSup, :start_link, [{:sup, row}]}},
      %{
        id: :processes,
        start: {Horde.ProcessesSupervisor, :start_link, [processes()]},
        type: :supervisor
      },
      {Horde.SignalShutdown, signal_to: [:sup]}
    ]

    {:ok, _} =
      Supervisor.start_link(children,
        strategy: :one_for_all,
        max_restarts: 0,
        name: :"sup.Supervisor"
      )

    spec = %{elem(row, 0) | start: {HC.Worker, :adopt, [:right, pid]}}
    {:ok, ^pid} = Horde.ProcessesSupervisor.start_child(:"sup.ProcessesSupervisor", spec)
    pid
  end

  # the first phase, with the real start of the child, up to where stop_warm_* begin
  def child_first(bob) do
    ready(bob)
    {:ok, _} = start_child(:right)
    known(bob, :right)
  end

  def child_second(alice) do
    wait(:up)
    tree()
    tell(alice, :up)
    wait(:join)
    join()
    wait(:go)
    turn()
  end

  # ... or the second one without the stop
  def child_warm_first(bob) do
    pid = receive(do: ({:child, pid} -> pid))
    {crdt, row} = with_child(pid)
    {:ok, _} = HC.WarmCrdt.start_link(crdt)
    {:ok, _} = HC.WarmSup.start_link({:sup, row})
    {:ok, _} = Horde.ProcessesSupervisor.start_link(processes())
    join()
    tell(bob, :join)
    Process.sleep(1000)
    pid
  end

  def child_warm_second(alice) do
    pid = tree_with_child()
    send(alice, {:child, pid})
    wait(:join)
    join()
  end

  def stop_warm_first(bob) do
    pid = child_warm_first(bob)
    tell(bob, :stop)
    Process.sleep(1000)
    now = running()
    {length(now), pid in now}
  end

  def stop_warm_second(alice) do
    child_warm_second(alice)
    wait(:stop)
    Horde.DynamicSupervisor.stop(:sup)
  end

  def one_new_child(view), do: view.result.alice == {:ok, {1, false}}

  # ---- P25: the right node stops while it starts a child for alice (carl, on the left,
  # stops it when the child says that it is starting)
  def lost_in_start_first(bob, carl) do
    ready(bob)
    spec = %{HC.Worker.spec(:right) | start: {HC.Worker, :start_and_tell, [:right, carl]}}

    case Horde.DynamicSupervisor.start_child(:sup, spec) do
      {:ok, _} -> :started
      {:error, _} -> :refused
    end
  end

  def stop_node(bob) do
    wait(:starting)
    GlaPlus.Node.stop(node(bob))
  end

  # ---- P26: the link goes at any moment while alice starts a child of the right node
  def lost_first(bob) do
    ready(bob)
    tell(bob, :go)

    case Horde.DynamicSupervisor.start_child(:sup, HC.Worker.spec(:right)) do
      {:ok, _} -> :started
      other -> other
    end
  end

  def lost_second(alice) do
    warm_second(alice)
    wait(:go)
    true = Node.disconnect(node(alice))
    :cut
  end

  # ---- laws, asked when a run has ended

  # P21, P22: the child ran on its node, known to both replicas; terminate_child/2 said :ok
  # and it runs nowhere, and no replica lists it
  def terminated(view, node) do
    match?({:ok, {{^node, {1, 1}}, :ok, [], {0, _}}}, view.result.alice) and
      match?({:ok, {0, _}}, view.result.bob)
  end

  # P27: and nothing is left of it in either of the two tables
  def no_rows(view) do
    match?({:ok, {_, :ok, [], {0, 0}}}, view.result.alice) and view.result.bob == {:ok, {0, 0}}
  end

  # P24: the child runs on both sides of a cut (Horde's documentation says so). When the
  # nodes are connected again no further one is started.
  def no_new_children(view) do
    {:ok, {_during, now, _first, _stopped, _left}} = view.result.alice
    now <= 2
  end

  # P29: what which_children/1 lists, terminate_child/2 can stop
  def all_stopped(view) do
    {:ok, {_during, _now, _first, stopped, left}} = view.result.alice
    left == 0 and Enum.all?(stopped, &(&1 == :ok))
  end

  # GlaPlus.Laws.no_orphan_workers/3: the children of a replica, as terminate_child/2 knows
  # them (the rows of processes_by_id, those of the other replica's children included)
  def children(view, sup) do
    case view.registered do
      %{^sup => pid} -> rows_of(view, view.states[pid])
      _ -> []
    end
  end

  defp rows_of(_view, nil), do: []

  defp rows_of(view, state),
    do: for({_id, {_member, _spec, pid}} <- view.tables[state.processes_by_id], do: pid)

  # the servers of the replicas have names; Horde.SignalShutdown has none, and its state is
  # the names it signals to
  def servers(view) do
    Map.values(view.registered) ++ for({pid, [:sup]} <- Map.to_list(view.states), do: pid)
  end

  # observe: what the two replicas know, without pids, ids and time stamps
  def known_to_both(view) do
    for {name, pid} <- Enum.sort(Map.to_list(view.registered)),
        do: {name, know(view, view.states[pid])}
  end

  defp know(view, %{processes_by_id: table} = s) do
    {:sup, for({_, {member, spec, _}} <- view.tables[table], do: {member, elem(spec.start, 1)}),
     length(view.tables[s.process_pid_to_id]), Map.values(s.members_info), s.local_process_count,
     Map.values(s.supervisor_ref_to_name)}
  end

  defp know(_view, %{crdt_state: crdt} = s) do
    {:crdt, Enum.sort(for({k, _} <- Map.to_list(crdt.value), do: kind(k))),
     Map.keys(s.neighbour_monitors)}
  end

  defp know(_view, %{child_id_to_pid: ids, children: children}),
    do: {:processes, map_size(ids), map_size(children)}

  defp know(_view, %{keys_ets_table: _} = s),
    do: {:reg, Enum.sort(s.members), Enum.sort(s.nodes)}

  defp know(_view, _), do: :other

  defp kind({:process, _}), do: :process
  defp kind(key), do: key

  def ends(view), do: view.result
end
