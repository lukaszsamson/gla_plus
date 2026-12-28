# The kernel's fairness predicates against the steps of the model, for every
# scenario of some test files (docs/STEP41.md, step 204). By hand, after a change
# to GlaCanRun, GlaCutNext, GlaCanPg, an action or GlaLive.inc; what the suite has
# of it is test/step204_fair_steps_test.exs.
#
#   scripts/fair_steps.sh test/step198_can_run_test.exs ...
#
# That runs the tests, writes down their scenarios (GlaPlus.FairSteps.Recorder)
# and compares each one, in _gla/fair_steps. A line for each: the verdict, the
# number of states, seconds, the name. What has a line already is not done again.
# LIMIT=900: seconds for one comparison (default 120). VIEW=1: one state for
# each view. RUNS=N: N random runs in place of every state (for a program with
# too many of them). ONLY=regex: of the names.
alias GlaPlus.FairSteps

[from, to] = System.argv()
limit = String.to_integer(System.get_env("LIMIT", "120"))
view = System.get_env("VIEW") == "1"
runs = System.get_env("RUNS")
random = if runs, do: [runs: String.to_integer(runs), depth: 250, seed: 1]
only = Regex.compile!(System.get_env("ONLY", ""))
done = if File.exists?(to), do: File.read!(to), else: ""

for {key, scenario} <- from |> File.read!() |> :erlang.binary_to_term(),
    scenario.name =~ only,
    not (done =~ "\t#{key}\t") do
  started = System.monotonic_time(:millisecond)

  {verdict, states, seen, text} =
    try do
      case FairSteps.compare(scenario, limit: limit, view: view, random: random) do
        {verdict, %{states: n, seen: seen}} -> {verdict, n, seen, nil}
        {verdict, text} -> {verdict, 0, [], text}
      end
    rescue
      error -> {:no_model, 0, [], Exception.message(error)}
    end

  if text, do: File.write!("#{to}.#{key}.txt", text)
  seconds = div(System.monotonic_time(:millisecond) - started, 1000)
  seen = Enum.map_join(seen, " ", fn {kind, act, out} -> "#{kind}/#{act}/#{out}" end)
  how = if random, do: "random", else: if(view, do: "view", else: "last")
  line = Enum.join([verdict, how, states, seconds, scenario.name, key, seen], "\t")
  File.write!(to, line <> "\n", [:append])
  IO.puts(line)
end

rows =
  for line <- to |> File.read!() |> String.split("\n", trim: true), do: String.split(line, "\t")

IO.inspect(Enum.frequencies_by(rows, &hd/1), label: "verdicts")
states = for [_, _, n | _] <- rows, do: String.to_integer(n)
IO.puts("#{length(rows)} programs, #{Enum.sum(states)} states")
kinds = for [_, _, _, _, _, _, seen] <- rows, s <- String.split(seen, " ", trim: true), do: s
IO.inspect(Enum.frequencies(kinds), label: "programs with a step", limit: :infinity)
met = Enum.map(kinds, &(&1 |> String.split("/") |> hd()))
IO.inspect(FairSteps.kinds() -- met, label: "kinds in no program")
