alias Campaign.Replace

%{
  name: "partition_replace",
  files: ["routing.ex", "replace.ex"],
  modules: [PartitionSupervisor],
  clients: [c1: {Replace, :run, []}],
  keep_alive: [:c1],
  shared_ets: true,
  clock: :quiet,
  stubs: %{{System, :schedulers_online, 0} => {Campaign.Routing, :two}},
  finally: [{Replace, :fresh}],
  bounds: %{max_int: 5_000, max_spawns: 5, max_stack: 30}
}
