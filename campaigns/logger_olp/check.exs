alias Campaign.Overload
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

for mode <- [:live, :abandon] do
  actual = Task.await(Task.async(fn -> Overload.run(mode) end))
  expected = if mode == :live, do: :clean, else: :late_reply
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
      finally: [GlaPlus.Laws.result_in(:c1, [{:ok, :clean}])],
      bounds: %{max_int: 3_000_000, max_mailbox: 6, max_spawns: 1, max_stack: 30},
      timeout: 30
    })

  IO.puts(GlaPlus.Check.format(result))
  [^actual] = result.terminals

  case mode do
    :live ->
      true = result.kind == :pass and result.exhaustive

    :abandon ->
      true =
        result.kind == :counterexample and
          result.property == "GlaPlus.Laws.Distributed.result_in/3"
  end
end
