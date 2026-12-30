file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

alias Campaign.{Borrower, PoolWorker}

run = fn name, clients, opts ->
  r =
    GlaPlus.Check.run(
      Map.merge(
        %{
          name: "pool_recovery_#{name}",
          files: [file],
          modules: [NimblePool],
          servers: [pool: {NimblePool, {PoolWorker, :state, 1, false, nil, -1}}],
          clients: clients,
          bounds: %{max_mailbox: 5, max_int: 20, min_int: -1, max_stack: 40},
          clock: :quiet,
          timeout: 90
        },
        opts
      )
    )

  IO.puts(GlaPlus.Check.format(r))
  r
end

pool = {:pid, :pool}

for command <- [:accept, :reject, :skip] do
  result =
    run.("monitor_#{command}", [client: {Borrower, :use_worker, [pool, command]}], %{
      keep_alive: [:client],
      checks: [:no_leftover_monitors]
    })

  if command == :accept do
    true = result.kind == :pass and result.exhaustive
  else
    true = result.kind == :counterexample and result.property == "no_leftover_monitors"
  end
end

immediate =
  run.("immediate", [alice: {Borrower, :immediate, [pool]}], %{finally: [{Borrower, :wrapped}]})

true = immediate.kind == :pass and immediate.exhaustive

for command <- [:accept, :reject, :skip, :wrap] do
  laws = if command == :wrap, do: [{Borrower, :wrapped}], else: []

  result =
    run.(
      "queue_#{command}",
      [
        holder: {Borrower, :hold, [pool, {:pid, :alice}, {:pid, :bob}, command]},
        alice: {Borrower, :wait_for_turn, [pool]},
        bob: {Borrower, :wait_for_turn, [pool]}
      ],
      %{observe: {Borrower, :results}, finally: laws}
    )

  case command do
    :skip ->
      true = result.kind == :counterexample and result.property == "Deadlock"
      [] = result.terminals

    :wrap ->
      true = result.kind == :counterexample and result.property == "Campaign.Borrower.wrapped/1"
      [{{:ok, :raw}, {:ok, :worker}}] = result.terminals

    other ->
      first = if other == :accept, do: :worker, else: "rejected"
      true = result.kind == :pass and result.exhaustive
      [{{:ok, ^first}, {:ok, :worker}}] = result.terminals
  end
end
