alias Campaign.SupervisedTasks
alias GlaPlus.Laws
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

for {mode, killed} <- [
      race: [:spawned2],
      cancel: [:spawned2],
      returned: [],
      linked: [:spawned2, :spawned3],
      independent: [:spawned2],
      shutdown: [],
      brutal: [:spawned2]
    ] do
  actual = Task.await(Task.async(fn -> SupervisedTasks.run(mode) end))
  IO.inspect(actual, label: "BEAM #{mode}")

  allowed =
    case mode do
      :cancel -> [nil]
      :returned -> [{:ok, :done}]
      :race -> [nil, {:ok, :done}]
      _ -> [:ok]
    end

  if mode == :brutal, do: :skipped = actual, else: true = actual in allowed

  covers =
    if mode == :race do
      [killed: Laws.result_in(:c1, ok: nil), finished: Laws.result_in(:c1, ok: {:ok, :done})]
    else
      []
    end

  scenario = %{
    name: "supervised_tasks_#{mode}",
    files: [file],
    clients: [c1: {SupervisedTasks, :run, [mode]}],
    keep_alive: [:c1],
    finally: [Laws.result_in(:c1, Enum.map(allowed, &{:ok, &1}))],
    cover_finally: covers,
    checks: [
      :no_leftover_processes,
      :no_leftover_monitors,
      :no_leftover_timers,
      :no_stray_messages
    ],
    expect_exit: Enum.map(killed, &{&1, :killed}),
    clock: :quiet,
    bounds: %{max_int: 5000, max_mailbox: 6, max_spawns: 3, max_stack: 30},
    timeout: 45
  }

  result = GlaPlus.Check.run(scenario)
  IO.puts(GlaPlus.Check.format(result))

  if mode == :brutal do
    true =
      result.kind == :counterexample and result.property == "GlaPlus.Laws.Distributed.result_in/3"
  else
    true = result.kind == :pass and result.exhaustive
  end
end
