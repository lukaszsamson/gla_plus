{all, _} = Code.eval_file(Path.join(__DIR__, "scenarios.exs"))

all
|> Enum.sort_by(fn {name, {number, _}} -> {number, name} end)
|> Enum.each(&IO.puts(elem(&1, 0)))
