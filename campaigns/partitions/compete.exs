alias Campaign.Resize

%{
  name: "partition_compete",
  files: ["routing.ex", "resize.ex"],
  modules: [PartitionSupervisor],
  clients: [c1: {Resize, :run, [:compete]}],
  keep_alive: [:c1],
  stubs: %{{System, :schedulers_online, 0} => {Campaign.Routing, :two}},
  registry: :source,
  shared_ets: true,
  clock: :quiet,
  finally: [{Resize, :serial}],
  cover_finally: [shrink_first: {Resize, :seen, [{1, 2}]}, grow_first: {Resize, :seen, [{2, 1}]}],
  bounds: %{max_int: 5_000, max_timer_fires: 4, max_spawns: 8, max_mailbox: 6, max_stack: 30},
  timeout: 90
}
