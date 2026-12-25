%{
  name: "ex_unit_batch",
  files: ["batch.ex"],
  modules: [ExUnit.Server],
  stubs: %{
    {:erlang, :monotonic_time, 0} => {Campaign.Batch, :now},
    {:erlang, :convert_time_unit, 3} => {Campaign.Batch, :convert}
  },
  clients: [c1: {Campaign.Batch, :run, []}],
  keep_alive: [:c1],
  shared_ets: true,
  finally: [{Campaign.Batch, :correct}],
  bounds: %{max_int: 5_000, max_spawns: 3, max_mailbox: 5, max_stack: 30},
  timeout: 45
}
