# elixir campaigns/local_order/table.exs [changed]
# From _gla/local_order/: one line for each scenario, with both modes; with
# `changed` only those whose verdict or set of ends differs or is not known.
root = Path.expand("../../_gla/local_order", __DIR__)
only_changed = System.argv() == ["changed"]

short = fn verdict ->
  verdict
  |> String.replace("COUNTEREXAMPLE ", "fails ")
  |> String.replace("PASS", "pass")
  |> String.replace(~r/[A-Z]\w+\.[\w.]*\.(?=\w+\/)/, "")
  |> String.slice(0, 60)
end

for pair <- ~w(28 29 27), file <- Path.wildcard(Path.join([root, pair, "*.txt"])) do
  campaign = Path.basename(file, ".txt")

  dir =
    case campaign do
      "task_stream" -> Path.join([root, pair, "ts", pair])
      "dynamic_supervisor" -> Path.join([root, pair, "ds", pair])
      "supervisor" -> Path.join([root, pair, "sv", pair])
      _ -> Path.join([root, pair, campaign])
    end

  # the last line of a check counts
  lines =
    for line <- File.stream!(file),
        [name, mode | rest] <- [String.split(String.trim(line), " | ")] do
      {{String.replace(name, ~r/^P[\d?] /, ""), mode}, rest}
    end

  checks = Map.new(lines)
  names = lines |> Enum.map(&elem(elem(&1, 0), 0)) |> Enum.uniq()
  prefix = if campaign == "task_stream", do: "source-", else: ""

  # the ends, and which run they are from
  ends = fn name, mode ->
    Enum.find_value(["", ".ends_only"], fn suffix ->
      path = Path.join(dir, "#{name}.#{prefix}#{mode}#{suffix}.ends")

      case File.read(path) do
        {:ok, "unknown" <> _} -> nil
        {:ok, text} -> text |> String.split("\n", trim: true) |> MapSet.new()
        _ -> nil
      end
    end)
  end

  verdict = fn name, mode ->
    case checks[{name, prefix <> mode}] do
      [v, states, seconds, _] -> {short.(v), states, seconds}
      nil -> {"not run", "-", "-"}
      other -> {short.(hd(other)), "-", "-"}
    end
  end

  rows =
    for name <- names do
      {va, sa, ta} = verdict.(name, "async")
      {vb, sb, tb} = verdict.(name, "all")
      {ea, eb} = {ends.(name, "async"), ends.(name, "all")}

      change =
        cond do
          ea && eb && not MapSet.subset?(ea, eb) ->
            "ENDS LOST"

          va != vb and not String.contains?(va <> vb, ["TIMEOUT", "not run", "NO RES"]) ->
            "verdict"

          ea && eb && ea != eb ->
            "ends"

          ea == nil or eb == nil ->
            "ends unknown"

          true ->
            "same"
        end

      count = &if(&1, do: MapSet.size(&1), else: "?")

      {change,
       "- `#{name}`: #{va}, #{sa}, #{ta} s, #{count.(ea)} -> #{vb}, #{sb}, #{tb} s, #{count.(eb)}#{if change != "same", do: " (**#{change}**)"}"}
    end

  tally = rows |> Enum.frequencies_by(&elem(&1, 0)) |> inspect()
  IO.puts("\n#{pair} #{campaign}: #{length(rows)} scenarios #{tally}")
  for {change, row} <- rows, not only_changed or change != "same", do: IO.puts(row)
end
