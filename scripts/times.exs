# Refreshes test/support/times.csv, by which scripts/partitions.sh divides
# the test files:
#
#     elixir scripts/times.exs RAW...
#
# RAW: a times.csv that a full or upstream run left in its log directory
# (scripts/matrix.sh, scripts/upstream.sh). A full run gives the times of
# the fast tier too. A file that RAW does not have keeps its line, unless
# it is gone.
path = "test/support/times.csv"

raw =
  for file <- System.argv(), line <- File.stream!(file) do
    [test_file, ms, _state, tags | _] = String.split(line, ",", parts: 5)
    {test_file, String.to_integer(ms), String.split(tags, "|", trim: true)}
  end

new =
  for {file, ms, tags} <- raw,
      "timing" not in tags,
      tier <-
        cond do
          "upstream" in tags -> ["upstream"]
          "slow" in tags -> []
          "full" in tags -> ["full"]
          true -> ["fast", "full"]
        end,
      reduce: %{},
      do: (acc -> Map.update(acc, {tier, file}, ms, &(&1 + ms)))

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
