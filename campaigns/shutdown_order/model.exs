alias Campaign.ShutdownOrder
file = Path.join(__DIR__, "tree.ex")
Code.require_file(file)

for {mode, expected} <- [ordered: [:job], reversed: :no_store, kill: :no_cleanup],
    System.argv() == [] or Atom.to_string(mode) in System.argv() do
  actual = Task.await(Task.async(fn -> ShutdownOrder.run(mode) end), 15_000)
  IO.inspect(actual, label: "BEAM #{mode}")
  ^expected = actual

  scenario = %{
    name: "order_#{mode}",
    files: [file],
    clients: [c1: {ShutdownOrder, :run, [mode]}],
    finally: [{ShutdownOrder, :outcome, [expected]}],
    checks: [
      :no_leftover_processes,
      :no_leftover_timers,
      :no_leftover_monitors,
      :no_stray_messages
    ],
    clock: :quiet,
    expect_exit:
      [spawned1: :shutdown, spawned2: :shutdown, spawned3: :shutdown] ++
        if(mode == :kill, do: [spawned4: :killed], else: []),
    bounds: %{max_int: 5000, max_mailbox: 6, max_spawns: 4, max_stack: 30},
    timeout: 90
  }

  result = GlaPlus.Check.run(scenario)
  IO.puts(GlaPlus.Check.format(result))
  true = result.kind == :pass and result.exhaustive

  if mode != :ordered do
    r = GlaPlus.Check.run(%{scenario | finally: [{ShutdownOrder, :saved}]})
    IO.puts(GlaPlus.Check.format(r))
    true = r.kind == :counterexample and r.property == "Campaign.ShutdownOrder.saved/1"
  end
end
