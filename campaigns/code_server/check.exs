alias Campaign.Loader

for {action, blocker} <- [
      ensure: "erlang:module_loaded/1 of gla_loader_sample",
      start: ":erlang.pre_loaded/0"
    ] do
  result =
    GlaPlus.Check.run(%{
      name: "code_server_#{action}",
      files: [Path.join(__DIR__, "client.ex")],
      modules: [:code, :code_server],
      clients: [c1: {Loader, action, []}],
      keep_alive: [:c1],
      bounds: %{max_int: 5000, max_mailbox: 6, max_spawns: 4, max_stack: 30},
      translate_timeout: 8,
      timeout: 15
    })

  IO.puts("#{action}\n" <> GlaPlus.Check.format(result))
  true = result.kind == :unsupported and result.reason =~ blocker
end
