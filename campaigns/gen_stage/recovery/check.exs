alias Campaign.Recovery

file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

for {mode, expected} <- [
      partial: {{[], 1, 1}, {[2], 1, 0}, {[2, 1], 0, 0}},
      full: {{[1], 1, 0}, {[1, 2], 0, 0}},
      both: {{[1], 0, 1}, {[1, 2], 0, 0}}
    ] do
  actual = Task.await(Task.async(fn -> Recovery.run(mode) end))
  IO.inspect(actual, label: "BEAM #{mode}")
  ^expected = actual

  scenario = %{
    name: "stage_recovery_#{mode}",
    files: [file],
    modules: [GenStage, GenStage.Utils, GenStage.Buffer, GenStage.DemandDispatcher],
    clients: [c1: {Recovery, :run, [mode]}],
    keep_alive: [:c1],
    clock: :quiet,
    observe: {Recovery, :observed},
    checks: [:no_leftover_processes, :no_leftover_monitors, :no_stray_messages],
    finally: [GlaPlus.Laws.result_in(:c1, ok: expected)],
    bounds: %{max_int: 10_000, max_stack: 40, max_spawns: 2, max_mailbox: 6},
    timeout: 120
  }

  result = GlaPlus.Check.run(scenario)
  IO.puts(GlaPlus.Check.format(result))
  true = result.kind == :pass and result.exhaustive
  [^actual] = result.terminals

  if mode == :partial do
    negative =
      GlaPlus.Check.run(%{
        scenario
        | name: "stage_recovery_drain",
          finally: [{Recovery, :drained}]
      })

    IO.puts(GlaPlus.Check.format(negative))
    true = negative.kind == :counterexample
    true = negative.property == "Campaign.Recovery.drained/1"
    [^actual] = negative.terminals
  end
end
