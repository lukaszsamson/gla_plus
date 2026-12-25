%{
  name: "partition_routing",
  files: ["routing.ex"],
  modules: [PartitionSupervisor],
  clients: [c1: {Campaign.Routing, :run, []}],
  keep_alive: [:c1],
  stubs: %{
    {System, :schedulers_online, 0} => {Campaign.Routing, :two},
    {PartitionSupervisor, :ensure_registry, 0} => {Campaign.Routing, :ready},
    {Registry, :lock, 3} => {Campaign.Routing, :lock}
  },
  shared_ets: true,
  finally: [{Campaign.Routing, :correct}],
  bounds: %{max_int: 5_000, max_spawns: 6, max_mailbox: 5, max_stack: 30},
  timeout: 45
}
