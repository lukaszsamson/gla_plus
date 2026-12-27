alias Campaign.Handoff

%{
  name: "registry_handoff",
  files: ["handoff.ex"],
  modules: [Registry, Registry.Partition],
  registry: :source,
  shared_ets: true,
  clients: [c1: {Handoff, :run, []}],
  keep_alive: [:c1],
  clock: :quiet,
  expect_exit: [spawned3: :killed, spawned4: :killed],
  checks: [:no_stray_messages],
  finally: [{Handoff, :recovered}],
  bounds: %{max_int: 5000, max_stack: 30, max_spawns: 5, max_mailbox: 8},
  timeout: 60
}
