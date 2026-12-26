# elixir compare.exs OUT_DIR (as TS_OUT, e.g. _gla/task_stream/28)
#
# Source against the written model: for each scenario and signal mode, the
# verdicts and the sets of ends. Reads what check.exs wrote; a set that the
# laws' run did not get (a crash stops it) is taken from the run with TS_ENDS=1.
[dir] = System.argv()

ends = fn name, mode ->
  ["#{name}.#{mode}.ends", "#{name}.#{mode}.ends_only.ends"]
  |> Enum.map(&Path.join(dir, &1))
  |> Enum.filter(&File.exists?/1)
  |> Enum.map(&File.read!/1)
  |> Enum.find("not known", &(not String.starts_with?(&1, "unknown")))
  |> String.split("\n", trim: true)
end

verdict = fn name, mode ->
  case File.read(Path.join(dir, "#{name}.#{mode}.txt")) do
    {:ok, text} -> text |> String.split("\n") |> hd() |> String.slice(0, 110)
    _ -> "not run"
  end
end

for name <- File.read!(Path.join(dir, "names")) |> String.split(), signals <- ["sync", "async"] do
  [s, m] = for k <- ["source", "model"], do: "#{k}-#{signals}"
  {vs, vm, es, em} = {verdict.(name, s), verdict.(name, m), ends.(name, s), ends.(name, m)}

  known? = es != ["not known"] and em != ["not known"]

  cond do
    not known? and not (vm =~ "UNSUPPORTED") ->
      IO.puts("NOT KNOWN  #{name} #{signals}: source #{vs}; model #{vm}")

    vs == vm and es == em ->
      IO.puts("same       #{name} #{signals}: #{vs} (#{length(es)} ends)")

    true ->
      IO.puts("DIFFERENT  #{name} #{signals}")
      if vs != vm, do: IO.puts("    source: #{vs}\n    model:  #{vm}")
      for e <- es -- em, do: IO.puts("    only source: #{String.slice(e, 0, 200)}")
      for e <- em -- es, do: IO.puts("    only model:  #{String.slice(e, 0, 200)}")
  end
end
