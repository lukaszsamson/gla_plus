reg = [
  Horde.Registry,
  Horde.RegistryImpl,
  Horde.RegistryImpl.State,
  Horde.Cluster,
  Horde.TableUtils,
  DeltaCrdt,
  DeltaCrdt.AWLWWMap,
  DeltaCrdt.AWLWWMap.Dots,
  DeltaCrdt.CausalCrdt,
  MerkleMap
]

# {left clients, right clients}: a client is name: {function, args}
two = fn left, right ->
  all = left ++ right

  %{
    modules: reg,
    clients: for({n, {f, args}} <- all, do: {n, {HC.Reg, f, args}}),
    nodes: [left: Keyword.keys(left), right: Keyword.keys(right)],
    keep_alive: Keyword.keys(all),
    observe: {HC.Reg, :ends}
  }
end

sup =
  (reg -- [Horde.Registry, Horde.RegistryImpl, Horde.RegistryImpl.State]) ++
    [
      Supervisor.Default,
      Horde.DynamicSupervisor,
      Horde.DynamicSupervisor.Member,
      Horde.DynamicSupervisorImpl,
      Horde.ProcessesSupervisor,
      Horde.SignalShutdown
    ]

twosup = fn left, right, more ->
  s = two.(left, right)

  s
  |> Map.merge(%{
    modules: sup,
    clients: for({n, {_, f, args}} <- s.clients, do: {n, {HC.Sup, f, args}}),
    observe: {HC.Sup, :ends}
  })
  |> Map.merge(more)
end

result = fn name, value -> GlaPlus.Laws.result_in(name, ok: value) end

p = fn name -> {:pid, name} end

# terminate_child/2 kills a child of HC.Worker
killed = fn last -> for n <- 7..last, do: {:"spawned#{n}", :killed} end

alice = p.(:alice)
bob = p.(:bob)
ann = p.(:ann)
r = HC.Reg

conflict = fn first, turns, left, right ->
  Map.merge(
    two.(
      [alice: first, ann: {left, [:a]}],
      bob: {:turns_second, [alice, turns]},
      ben: {right, [:b]}
    ),
    %{
      # which of the two loses is not said here: the laws do
      allow_crash: true,
      expect_exit:
        for(
          {n, v, w} <- [{:ann, :a, :ben}, {:ben, :b, :ann}],
          v <- [v, {:new, v}],
          do: {n, {:name_conflict, {:k, v}, :reg, p.(w)}}
        ),
      finally: [{r, :one_owner, [:ann, :ben]}, {r, :loser_told, [:ann, :ben]}]
    }
  )
end

handover = fn between ->
  Map.merge(
    two.(
      [
        alice: {:handover_first, [bob, ann, p.(:amy), between]},
        ann: {:register_and_leave, [alice]},
        amy: {:register_and_stay, [alice, :b]}
      ],
      bob: {:turns_second, [alice, 1 + between]}
    ),
    %{
      allow_crash: true,
      expect_exit: [ann: {:name_conflict, {:k, :a}, :reg, p.(:amy)}],
      finally: [{r, :all_live, [[:ann, :amy]]}, {r, :found_by_both?, [:amy]}]
    }
  )
end

terminate = fn node, turns, laws ->
  twosup.(
    [alice: {:terminate_first, [bob, node]}],
    [bob: {:turns_second, [alice, turns]}],
    %{expect_exit: killed.(8), finally: laws}
  )
end

cut = fn law ->
  twosup.([alice: {:cut_first, [bob]}], [bob: {:turns_second, [alice, 3]}], %{
    bounds: %{max_spawns: 14},
    expect_exit: killed.(14),
    finally: [{HC.Sup, law, []}]
  })
end

%{
  reg_idle: {1, two.([alice: {:idle_first, [bob]}], bob: {:idle_second, [alice]})},
  reg_conflict:
    {2, conflict.({:conflict_first, [bob, [ann, p.(:ben)]]}, 1, :register, :register)},
  reg_conflict_race:
    {3, conflict.({:race_first, [bob, [ann, p.(:ben)]]}, 2, :register, :register)},
  reg_conflict_update:
    {4, conflict.({:update_first, [bob, [ann, p.(:ben)]]}, 1, :register_and_update, :register)},
  reg_handover: {5, handover.(0)},
  reg_handover_slow: {6, handover.(1)},
  reg_foreign:
    {7,
     Map.merge(
       two.(
         [
           alice: {:foreign_first, [bob, ann, p.(:amy)]},
           ann: {:register_and_stay, [alice, :a]},
           amy: {:unregister, [alice]}
         ],
         bob: {:turns_second, [alice, 1]}
       ),
       %{finally: [{r, :found_by_both?, [:ann]}]}
     )},
  reg_death:
    {8,
     Map.merge(
       two.([alice: {:death_first, [bob, ann]}, ann: {:register_and_stay, [alice, :a]}],
         bob: {:death_second, [alice]}
       ),
       %{
         expect_exit: [ann: :killed],
         finally: [
           GlaPlus.Laws.result_in(:alice, ok: {nil, 0}),
           GlaPlus.Laws.result_in(:bob, ok: {nil, 0})
         ]
       }
     )},
  reg_down:
    {9,
     Map.merge(
       two.([alice: {:down_first, [bob, p.(:ben)]}],
         bob: {:down_second, [alice]},
         ben: {:register_and_stay, [alice, :b]}
       ),
       %{
         expect_exit: for(n <- [:bob, :ben, :spawned3, :spawned4], do: {n, :"$nodedown"}),
         # (the row of the lost node stays in the table: count/1 is 1)
         finally: [GlaPlus.Laws.result_in(:alice, ok: {{nil, 1}, {alice, :a}})]
       }
     )},
  reg_cut:
    {10,
     Map.merge(
       two.([alice: {:cut_first, [bob, ann]}, ann: {:register, [:a]}],
         bob: {:cut_second, [alice]},
         ben: {:register_when_cut, [alice, :b]}
       ),
       %{
         allow_crash: true,
         expect_exit: [
           ann: {:name_conflict, {:k, :a}, :reg, p.(:ben)},
           ben: {:name_conflict, {:k, :b}, :reg, ann}
         ],
         finally: [{r, :one_owner, [:ann, :ben]}, {r, :loser_told, [:ann, :ben]}]
       }
     )},
  reg_auto:
    {11,
     Map.merge(
       two.([alice: {:auto_first, [bob, ann]}, ann: {:register_and_stay, [alice, :a]}],
         bob: {:auto_second, [alice]}
       ),
       %{modules: [Horde.NodeListener | reg], finally: [{r, :found_by_both?, [:ann]}]}
     )},
  reg_start_one:
    {12,
     Map.merge(two.([alice: {:start_one, [bob]}], bob: {:nothing, [alice]}), %{
       modules: [Supervisor.Default | reg]
     })},
  reg_start_two:
    {13,
     Map.merge(two.([alice: {:up_first, [bob]}], bob: {:up_second, [alice]}), %{
       modules: [Supervisor.Default | reg]
     })},
  sup_idle: {20, twosup.([alice: {:idle_first, [bob]}], [bob: {:idle_second, [alice]}], %{})},
  sup_terminate_remote: {21, terminate.(:right, 2, [{HC.Sup, :terminated, [:right]}])},
  sup_terminate_local: {22, terminate.(:left, 0, [{HC.Sup, :terminated, [:left]}])},
  sup_pid_rows: {27, terminate.(:left, 0, [{HC.Sup, :no_rows, []}])},
  sup_down:
    {23,
     twosup.([alice: {:down_first, [bob]}], [bob: {:turns_second, [alice, 1]}], %{
       bounds: %{max_spawns: 10},
       expect_exit: [bob: :"$nodedown"] ++ for(n <- 1..10, do: {:"spawned#{n}", :"$nodedown"}),
       finally: [result.(:alice, {1, false, {1, 1}})]
     })},
  sup_cut: {24, cut.(:no_new_children)},
  sup_cut_orphans: {29, cut.(:all_stopped)},
  sup_stop:
    {28,
     twosup.([alice: {:stop_first, [bob]}], [bob: {:stop_second, [alice]}], %{
       bounds: %{max_spawns: 11},
       expect_exit: for(n <- 7..11, do: {:"spawned#{n}", :killed}),
       finally: [{HC.Sup, :one_new_child, []}]
     })},
  sup_lost:
    {25,
     twosup.(
       [alice: {:lost_in_start_first, [bob, p.(:carl)]}, carl: {:stop_node, [bob]}],
       [bob: {:idle_second, [alice]}],
       %{
         expect_exit:
           for(n <- [:bob, :spawned4, :spawned5, :spawned6, :spawned7], do: {n, :"$nodedown"})
       }
     )},
  sup_lost_any: {26, twosup.([alice: {:lost_first, [bob]}], [bob: {:lost_second, [alice]}], %{})}
}
