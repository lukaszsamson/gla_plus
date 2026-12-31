alias Campaign.{FinchClient, FinchGate}
alias GlaPlus.Check

file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

for {mode, expected} <- [
      cancel: [:cancelled],
      queued: [:unserved],
      granted: [:served],
      race: [:served, :unserved]
    ] do
  IO.inspect(mode)

  scenario = %{
    name: "finch_waiter_#{mode}",
    files: [file],
    modules: [Finch.HTTP1.Pool, Finch.HTTP1.PoolMetrics, Finch.HTTP1.Conn, NimblePool],
    clients: [holder: {FinchClient, :run, [mode]}],
    keep_alive: [:holder],
    allow_crash: false,
    expect_exit: [spawned4: if(mode == :cancel, do: :shutdown, else: :killed)],
    stubs: %{
      {Campaign.FinchGate, :queued, 1} => {FinchGate, :quiet},
      {Finch.Telemetry, :start, 2} => {FinchGate, :start_telemetry},
      {System, :monotonic_time, 0} => {FinchGate, :now},
      {System, :monotonic_time, 1} => {FinchGate, :now},
      {:erlang, :monotonic_time, 0} => {FinchGate, :now},
      {:erlang, :monotonic_time, 1} => {FinchGate, :now}
    },
    clock: :quiet,
    observe: {FinchClient, :observed},
    bounds: %{max_int: 20000, max_stack: 40, max_mailbox: 5, max_spawns: 4},
    invariants: [GlaPlus.Laws.bounded_concurrency({FinchClient, :active}, 1)],
    cover: [loan: {FinchClient, :at_capacity}],
    finally: [GlaPlus.Laws.quiescent_mailboxes([:holder])],
    timeout: 35
  }

  result = Check.run(scenario)
  IO.puts(Check.format(result))
  true = result.kind == :pass and result.exhaustive
  ends = for action <- expected, do: {action, {0, 1}}
  true = Enum.sort(result.terminals) == Enum.sort(ends)

  if mode == :race do
    control =
      Check.run(%{
        scenario
        | name: "finch_waiter_never_granted",
          finally: [{FinchClient, :never_granted}]
      })

    true =
      control.kind == :counterexample and
        control.property == "Campaign.FinchClient.never_granted/1"

    IO.puts("The waiter can get the slot before the kill.")
  end
end
