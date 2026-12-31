# The property check stays in test/step92_highlander_test.exs. Only enumerate
# terminal observations here. In particular, never report a partial set.
alias GlaPlus.{Check, TLC}
alias GlaPlus.TLC.{Output, Value}

spec = %{id: :one, start: {Fix.HlChild, :start_link, [false]}}

dir =
  Check.prepare!(%{
    name: "highlander_ends",
    files: ["test/fixtures/highlander.ex"],
    ebin: [GlaPlus.Upstream.ebin(:highlander)],
    modules: [Highlander],
    clients: [
      lcli: {Fix.HlClient, :start_owner, [spec, {:pid, :rcli}]},
      rcli: {Fix.HlClient, :watcher, [spec, {:pid, :third}]},
      third: {Fix.HlClient, :disconnect_owner, [{:pid, :lcli}]}
    ],
    nodes: [left: [:lcli], right: [:rcli], third: [:third]],
    connect_all: true,
    bounds: %{max_spawns: 8},
    # alive/1 reads the spare slots directly. Only the separate property
    # test needs the history to identify the parent of each child.
    observe: {Fix.HlProps, :alive}
  })

File.cp!(Path.join(__DIR__, "Highlander.tla"), Path.join(dir, "Highlander.tla"))

config =
  dir
  |> Path.join("outcomes.cfg")
  |> File.read!()
  |> String.replace("NEXT Next\n", "NEXT HlNext\n")
  |> String.replace("VIEW view\n", "VIEW HlView\n")

File.write!(Path.join(dir, "ends.cfg"), config)

{status, raw} =
  TLC.run(dir, module: "Highlander.tla", config: "ends.cfg", workers: 8, timeout: 300)

out = Output.parse(raw)

if status == :finished and out.outcome == :no_error and
     not String.contains?(raw, ["GLA_TIMER_CUT", "GLA_CALL_CUT", "GLA_ETS_BATCH"]) do
  IO.inspect(out.stats)
  out.terminals |> Enum.map(&Value.term/1) |> Enum.uniq() |> Enum.sort() |> Enum.each(&IO.puts/1)
else
  reason =
    case {status, out.outcome} do
      {:timeout, _} -> "300 s limit"
      {_, {:invariant, "GlaNoHalt"}} -> inspect(List.last(out.trace).vars["halt"])
      {_, :no_error} -> "bound reached"
      {_, other} -> inspect(other)
    end

  IO.puts(:stderr, "Incomplete search (#{reason}). No ending set available.")

  raw
  |> String.split("\n")
  |> Enum.filter(&String.starts_with?(&1, "Progress("))
  |> List.last()
  |> then(fn line -> if line, do: IO.puts(:stderr, line) end)

  System.halt(2)
end
