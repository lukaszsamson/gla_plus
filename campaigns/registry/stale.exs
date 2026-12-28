# Whether a request that begins after a name or a subscription is gone goes to
# the process that had it (Laws.no_stale_routing):
#
#   mix run campaigns/registry/stale.exs [case ...]
alias Campaign.StaleEntry
alias GlaPlus.{Check, Laws}
file = Path.join(__DIR__, "stale.ex")
Code.require_file(file)

# {case, what counts as a confirmed handoff, whether the law holds, what the
# runs come to}
ends = [first: {:first, :next}, nobody: {:nobody, :next}, next: {:next, :next}]

cases = [
  {:kill, :retired, true, ends},
  {:leave, :retired, true, ends},
  {:kept, :retired, false, []},
  {:subscriber_left, :retired, true, [nobody: 0]},
  {:subscriber_killed, :retired, false, []},
  {:subscriber_killed, :replaced, true, [cleaned: 0, dead: 1]}
]

for {how, confirmed, holds?, ends} <- cases,
    System.argv() == [] or to_string(how) in System.argv() do
  IO.puts("== #{how}, confirmed: #{inspect(confirmed)}")

  scenario = %{
    name: "registry_stale_#{how}_#{confirmed}",
    files: [file],
    registry: :source,
    shared_ets: true,
    clients: [c1: {StaleEntry, :run, [how]}],
    keep_alive: [:c1],
    clock: :quiet,
    allow_crash: true,
    expect_exit: if(how in [:kill, :subscriber_killed], do: [spawned3: :killed], else: []),
    invariants: [
      Laws.no_stale_routing({StaleEntry, :owners}, operations: [:ask], confirmed: confirmed)
    ],
    cover: [asked: Laws.covers_operation(:ask)],
    cover_finally: for({name, value} <- ends, do: {name, {StaleEntry, :ends, [value]}}),
    bounds: %{max_int: 5000, max_stack: 30, max_spawns: 6, max_mailbox: 8},
    timeout: 600
  }

  result = Check.run(scenario)
  IO.puts(Check.format(result))

  if holds? do
    true = result.kind == :pass and result.exhaustive
  else
    true = result.kind == :counterexample and result.property == "GlaPlus.Operation.routed/4"
  end
end
