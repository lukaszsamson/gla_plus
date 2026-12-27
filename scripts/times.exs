# Refreshes test/support/times.csv, by which scripts/partitions.sh divides
# the test files:
#
#     elixir scripts/times.exs RAW...
#
# Each RAW is one times.csv from scripts/check.sh, scripts/matrix.sh
# or scripts/upstream.sh. Sum the tests of each file within a run, then
# take the median across runs of that tier. The fast tier has smaller
# generators. Keep the weights of files and tiers the runs did not cover.
path = "test/support/times.csv"

totals = fn raw ->
  rows =
    for line <- File.stream!(raw) do
      [file, ms, _state, tags | _] = String.split(line, ",", parts: 5)
      {file, String.to_integer(ms), String.split(tags, "|", trim: true)}
    end

  # Untagged tests run in both tiers. The formatter's (module) lines
  # are untagged too, including those of upstream modules.
  tier = if Enum.any?(rows, fn {_, _, tags} -> "full" in tags end), do: "full", else: "fast"
  upstream = for {file, _, tags} <- rows, "upstream" in tags, into: MapSet.new(), do: file

  for {file, ms, tags} <- rows,
      "timing" not in tags,
      "slow" not in tags or file in upstream,
      reduce: %{} do
    sums ->
      key = {if(file in upstream, do: "upstream", else: tier), file}
      Map.update(sums, key, ms, &(&1 + ms))
  end
end

median = fn times ->
  sorted = Enum.sort(times)
  n = length(sorted)
  div(Enum.at(sorted, div(n - 1, 2)) + Enum.at(sorted, div(n, 2)), 2)
end

new =
  System.argv()
  |> Enum.flat_map(totals)
  |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  |> Map.new(fn {key, times} -> {key, median.(times)} end)

old =
  for line <- String.split(File.read!(path), "\n", trim: true),
      [tier, file, ms] = String.split(line, ","),
      into: %{},
      do: {{tier, file}, String.to_integer(ms)}

lines =
  for {{tier, file}, ms} <- Enum.sort(Map.merge(old, new)),
      File.exists?(file),
      do: "#{tier},#{file},#{ms}\n"

File.write!(path, lines)
IO.puts("#{path}: #{length(lines)} lines")
