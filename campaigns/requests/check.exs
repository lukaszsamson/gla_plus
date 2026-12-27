alias Campaign.Requests
alias GlaPlus.Laws
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

for mode <- [:wait, :abandon, :check, :down, :leak, :missing, :partial, :race] do
  {actual, messages} =
    Task.await(
      Task.async(fn ->
        result = Requests.run(mode)
        {:messages, messages} = Process.info(self(), :messages)
        {result, messages}
      end)
    )

  IO.inspect({actual, messages}, label: "BEAM #{mode} result and mailbox")
  allowed = if mode == :race, do: [:abandoned, :received], else: [:ok]
  true = actual in allowed

  if mode == :leak do
    2 = Enum.count(messages, &match?({[:alias | _], :released}, &1))
  else
    [] = messages
  end

  scenario = %{
    name: "requests_#{mode}",
    files: [file],
    modules: [:gen_server, :gen],
    stubs: %{{:gen, :timeout_value, 1} => {Requests, :timeout_value}},
    clients: [c1: {Requests, :run, [mode]}],
    keep_alive: [:c1],
    finally: [Laws.result_in(:c1, Enum.map(allowed, &{:ok, &1}))],
    cover_finally:
      for(outcome <- allowed, mode == :race, do: {outcome, Laws.result_in(:c1, ok: outcome)}),
    checks: [:no_leftover_processes, :no_leftover_monitors, :no_stray_messages],
    clock: :quiet,
    bounds: %{max_int: 5000, max_mailbox: 6, max_spawns: 1, max_stack: 30},
    timeout: 45
  }

  result = GlaPlus.Check.run(scenario)
  IO.puts(GlaPlus.Check.format(result))

  if mode == :leak do
    true = result.kind == :counterexample and result.property == "no_stray_messages"
  else
    true = result.kind == :pass and result.exhaustive
  end
end
