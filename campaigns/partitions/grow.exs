alias Campaign.Resize

%{
  name: "partition_grow",
  files: ["routing.ex", "resize.ex"],
  modules: [PartitionSupervisor],
  clients: [c1: {Resize, :run, [:grow]}],
  keep_alive: [:c1],
  stubs: %{{System, :schedulers_online, 0} => {Campaign.Routing, :two}},
  registry: :source,
  shared_ets: true,
  clock: :quiet,
  finally: [{Resize, :fresh}],
  cover_finally: [before: {Resize, :seen, [:before]}, after: {Resize, :seen, [:after]}],
  bounds: %{max_int: 5_000, max_timer_fires: 4, max_spawns: 7, max_mailbox: 6, max_stack: 30},
  timeout: 90
}
