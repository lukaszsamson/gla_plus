alias Campaign.Requests
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

for mode <- [:wait, :abandon, :check, :down, :leak] do
  messages =
    Task.await(
      Task.async(fn ->
        :ok = Requests.run(mode)
        {:messages, messages} = Process.info(self(), :messages)
        messages
      end)
    )

  IO.inspect(messages, label: "BEAM #{mode} mailbox")

  if mode == :leak do
    2 = Enum.count(messages, &match?({[:alias | _], :released}, &1))
  else
    [] = messages
  end

  scenario = %{
    name: "requests_#{mode}",
    files: [file],
    modules: [:gen_server],
    stubs: %{{:gen, :timeout_value, 1} => {Requests, :timeout_value}},
    clients: [c1: {Requests, :run, [mode]}],
    keep_alive: [:c1],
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
