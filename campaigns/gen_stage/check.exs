alias Campaign.Demand
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

buffered = [{0, 1}]
either = [{0, 1}, {1, 0}]

for {mode, allowed} <- [emit_first: [{1, 0}], confirmed: buffered, race: either] do
  actual = Task.await(Task.async(fn -> Demand.run(mode) end))
  IO.inspect(actual, label: "BEAM #{mode}")
  true = actual in allowed
end

for {mode, signals, allowed} <- [
      {:race, false, buffered},
      {:race, true, buffered},
      {:race, :all, either},
      {:confirmed, :all, buffered}
    ] do
  scenario = %{
    name: "stage_cancel_#{mode}_#{signals}",
    files: [file],
    modules: [GenStage, GenStage.Utils, GenStage.Buffer, GenStage.DemandDispatcher],
    clients: [c1: {Demand, :run, [mode]}],
    keep_alive: [:c1],
    clock: :quiet,
    async_signals: signals,
    observe: {Demand, :observed},
    checks: [:no_leftover_processes, :no_leftover_monitors, :no_stray_messages],
    finally: [GlaPlus.Laws.result_in(:c1, Enum.map(allowed, &{:ok, &1}))],
    bounds: %{max_int: 10_000, max_stack: 32, max_spawns: 2, max_mailbox: 6},
    timeout: 90
  }

  result = GlaPlus.Check.run(scenario)
  IO.puts(GlaPlus.Check.format(result))
  true = result.kind == :pass and result.exhaustive
  true = Enum.sort(result.terminals) == Enum.sort(allowed)

  if mode == :race and signals == :all do
    negative =
      GlaPlus.Check.run(%{
        scenario
        | name: "stage_cancel_barrier",
          finally: [{Demand, :buffered}]
      })

    IO.puts(GlaPlus.Check.format(negative))
    true = negative.kind == :counterexample
    true = negative.property == "Campaign.Demand.buffered/1"
    true = {1, 0} in negative.terminals
  end
end
