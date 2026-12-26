alias Campaign.RegistryLock
alias GlaPlus.Check

for restart <- [false, true] do
  scenario = %{
    name: "registry_lock_#{restart}",
    files: [Path.join(__DIR__, "lock.ex")],
    registry: :source,
    shared_ets: true,
    clients: [c1: {RegistryLock, :run, [restart]}],
    keep_alive: [:c1],
    clock: :quiet,
    expect_exit: if(restart, do: [spawned2: :killed], else: []),
    finally: [{RegistryLock, :exclusive}],
    bounds: %{max_int: 5000, max_stack: 30, max_spawns: 5, max_mailbox: 8},
    timeout: 60
  }

  result = Check.run(scenario)
  IO.puts("#{scenario.name}\n" <> Check.format(result))

  if restart do
    true =
      result.kind == :counterexample and result.property == "Campaign.RegistryLock.exclusive/1"
  else
    true = result.kind == :pass and result.exhaustive
  end
end
