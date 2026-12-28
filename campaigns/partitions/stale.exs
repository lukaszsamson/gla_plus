# Whether a request that begins after the child of its key was replaced goes to
# the one before (Laws.no_stale_routing):
#
#   mix run campaigns/partitions/stale.exs [kill | shrink ...]
alias Campaign.StaleRoute
alias GlaPlus.{Check, Laws}
file = Path.join(__DIR__, "stale.ex")
Code.require_file(file)

for {how, confirmed, holds?} <- [
      {:kill, :retired, false},
      {:kill, :replaced, true},
      {:shrink, :retired, true}
    ],
    System.argv() == [] or to_string(how) in System.argv() do
  IO.puts("== #{how}, confirmed: #{inspect(confirmed)}")

  scenario = %{
    name: "partition_stale_#{how}_#{confirmed}",
    files: [file],
    modules: [PartitionSupervisor],
    clients: [c1: {StaleRoute, :run, [how]}],
    keep_alive: [:c1],
    shared_ets: true,
    clock: :quiet,
    stubs: %{
      {System, :schedulers_online, 0} => {StaleRoute, :two},
      {PartitionSupervisor, :ensure_registry, 0} => {StaleRoute, :ready},
      {Registry, :lock, 3} => {StaleRoute, :lock}
    },
    invariants: [
      Laws.no_stale_routing({StaleRoute, :owners}, operations: [:ask], confirmed: confirmed)
    ],
    cover: [asked: Laws.covers_operation(:ask)],
    expect_exit: if(how == :kill, do: [spawned3: :killed], else: []),
    bounds: %{max_int: 5_000, max_spawns: 5, max_mailbox: 6, max_stack: 30},
    timeout: 300
  }

  result = Check.run(scenario)
  IO.puts(Check.format(result))

  if holds? do
    true = result.kind == :pass and result.exhaustive
  else
    true = result.kind == :counterexample and result.property == "GlaPlus.Operation.routed/4"
  end
end
