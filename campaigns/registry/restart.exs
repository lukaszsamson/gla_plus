alias Campaign.{RegistryRestart, Signals}
Code.require_file("../signals.ex", __DIR__)

for {kind, expected} <- [unique: :registered_again, duplicate: :retained] do
  scenario = %{
    name: "registry_restart_#{kind}",
    files: [Path.join(__DIR__, "restart.ex")],
    registry: :source,
    shared_ets: true,
    stubs: %{{:erlang, :phash2, 2} => {RegistryRestart, :bucket}},
    clients: [c1: {RegistryRestart, :run, [kind]}],
    keep_alive: [:c1],
    clock: :quiet,
    expect_exit: [spawned2: :killed],
    finally: [{RegistryRestart, :seen, [expected]}],
    bounds: %{max_int: 5000, max_stack: 30, max_spawns: 5, max_mailbox: 8},
    timeout: 60
  }

  Signals.check(scenario, :pass)
end
