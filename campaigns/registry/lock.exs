alias Campaign.{Execution, RegistryLock, Signals}
alias GlaPlus.Laws
Code.require_file("../signals.ex", __DIR__)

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

  # Keep the original marker check. In a separate run, inspect the live
  # callbacks at every state, before either caller has to return.
  instrumented =
    Map.merge(scenario, %{
      name: "registry_lock_active_#{restart}",
      files: [Path.join(__DIR__, "../execution.ex") | scenario.files],
      servers: [ledger: {Execution, []}],
      clients: [c1: {RegistryLock, :run, [restart, {:pid, :ledger}]}],
      invariants: [Laws.exclusive_execution({Execution, :active})],
      cover: [busy: {Execution, :busy}],
      finally: [{Execution, :idle}]
    })

  for {check, property} <- [
        {scenario, "Campaign.RegistryLock.exclusive/1"},
        {instrumented, "GlaPlus.Laws.Distributed.exclusive_execution/2"}
      ] do
    Signals.check(check, if(restart, do: property, else: :pass))
  end
end
