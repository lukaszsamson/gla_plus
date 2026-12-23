# Refreshes test/support/times.csv, by which scripts/partitions.sh divides
# the test files:
#
#     elixir scripts/times.exs RAW...
#
# RAW: a times.csv that a full or upstream run left in its log directory
# (scripts/check.sh, scripts/matrix.sh, scripts/upstream.sh). A run
# refreshes the lines of its own tier only: the generators are smaller in
# the fast one. A file that RAW does not have keeps its line, unless it is
# gone.
path = "test/support/times.csv"

raw =
  for file <- System.argv(), line <- File.stream!(file) do
    [test_file, ms, _state, tags | _] = String.split(line, ",", parts: 5)
    {test_file, String.to_integer(ms), String.split(tags, "|", trim: true)}
  end

full? = Enum.any?(raw, fn {_, _, tags} -> "full" in tags end)

tiers = fn tags ->
  cond do
    "timing" in tags -> []
    "upstream" in tags -> ["upstream"]
    "slow" in tags -> []
    "full" in tags -> ["full"]
    full? -> ["full"]
    true -> ["fast"]
  end
end

new =
  for {file, ms, tags} <- raw, tier <- tiers.(tags), reduce: %{} do
    sums -> Map.update(sums, {tier, file}, ms, &(&1 + ms))
  end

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
