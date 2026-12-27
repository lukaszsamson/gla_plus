{all, _} = Code.eval_file(Path.join(__DIR__, "scenarios.exs"))

for {name, {area, modules, _, _, _}} <- Enum.sort_by(all, fn {n, s} -> {elem(s, 0), n} end),
    module <- modules,
    do: IO.puts("#{name} #{module |> Module.split() |> List.last()} #{area}")
