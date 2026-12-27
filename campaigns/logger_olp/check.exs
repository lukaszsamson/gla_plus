alias Campaign.Overload
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

for {mode, expected, wanted} <- [
      {:live, :clean, :clean},
      {:abandon, :late_reply, :clean},
      {:fresh, [:a], [:a]},
      {:rollover, [:a, :b], [:a]}
    ] do
  actual = Task.await(Task.async(fn -> Overload.run(mode) end))
  IO.inspect(actual, label: "BEAM #{mode}")
  ^expected = actual

  result =
    GlaPlus.Check.run(%{
      name: "logger_#{mode}",
      files: [file],
      modules: [:logger_olp],
      stubs: %{
        {:erlang, :process_flag, 2} => {Overload, :flag},
        {:erlang, :monotonic_time, 1} => {Overload, :now},
        {:erlang, :process_info, 2} => {Overload, :info}
      },
      clients: [c1: {Overload, :run, [mode]}],
      keep_alive: [:c1],
      observe: {Overload, :observed},
      finally: [GlaPlus.Laws.result_in(:c1, [{:ok, wanted}])],
      bounds: %{
        min_int: if(mode == :rollover, do: -500_001, else: -8),
        max_int: 3_000_000,
        max_mailbox: 6,
        max_spawns: 1,
        max_stack: 30
      },
      timeout: 30
    })

  IO.puts(GlaPlus.Check.format(result))
  [^actual] = result.terminals

  case mode do
    m when m in [:live, :fresh] ->
      true = result.kind == :pass and result.exhaustive

    m when m in [:abandon, :rollover] ->
      true =
        result.kind == :counterexample and
          result.property == "GlaPlus.Laws.Distributed.result_in/3"
  end
end
