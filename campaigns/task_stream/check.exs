# mix run --no-compile campaigns/task_stream/check.exs NAME source|model sync|async|all [MUTANT_EBIN]
#
# Checks one scenario and prints one line:
#   name | mode | verdict | distinct states | seconds | ends
# The whole report goes to the file $TS_OUT/NAME.MODE.txt, the set of ends of
# the runs to $TS_OUT/NAME.MODE.ends (sorted, one a line).
[name, stream, signals | rest] = System.argv()
here = __DIR__
{all, _} = Code.eval_file(Path.join(here, "scenarios.exs"))
{property, scenario} = Map.get(all, String.to_atom(name)) || raise("unknown scenario: #{name}")
unless signals in ["sync", "async", "all"], do: raise("expected sync, async or all")
unless stream in ["source", "model"], do: raise("expected source or model")
if rest != [] and stream != "source", do: raise("mutants require source")

# ebin is a search path. A missing replacement would silently run the
# original module under the name of the mutant.
if length(rest) > 1, do: raise("expected at most one mutant directory")
mutant = List.first(rest)

if mutant do
  path = Path.join(mutant, "Elixir.Task.Supervised.beam")

  unless match?({:ok, {Task.Supervised, _}}, :beam_lib.md5(String.to_charlist(path))) do
    raise "missing or invalid replacement: #{path}"
  end
end

mode =
  Enum.join([stream, signals] ++ if(mutant, do: [Path.basename(mutant)], else: []), "-")

# How processes may end without its being a crash: the tasks as their work
# or a kill ends them, c1 as its scenario's law allows. Everything else is a
# NoCrash counterexample.
callers =
  for {GlaPlus.Laws.Distributed, :result_in, [:c1, allowed]} <- scenario[:finally] || [],
      {:exit, reason} <- allowed,
      do: {:c1, reason}

# (:timeout: a task under a supervisor that got no work for 5000 ms; the
# caller's own reason reaches the helper and its tasks by their links)
tasks =
  for n <- 1..7,
      reason <-
        [:boom, :other, :killed, :shutdown, :noproc, :timeout] ++
          [{:shutdown, :killed}, {:shutdown, :noproc}, {:noproc, []}] ++
          Keyword.values(callers),
      do: {:"spawned#{n}", reason}

expect_exit = Enum.uniq(tasks) ++ callers ++ (scenario[:caller_exits] || [])
scenario = Map.delete(scenario, :caller_exits)

# laws: what is to hold. only the ends: every law dropped, so that the ends of
# all runs are there to compare also where a law fails.
only_ends = System.get_env("TS_ENDS") == "1"

scenario =
  Map.merge(scenario, %{
    name: "ts_#{name}_#{String.replace(mode, "-", "_")}#{if only_ends, do: "_ends"}",
    files: [Path.join(here, "client.ex")],
    ebin: List.wrap(mutant),
    task_stream: String.to_atom(stream),
    async_signals: %{"sync" => false, "async" => true, "all" => :all}[signals],
    expect_exit: expect_exit,
    observe: {TS.P, :ends},
    timeout: String.to_integer(System.get_env("TS_TLC_TIMEOUT") || "300"),
    bounds:
      Map.merge(
        %{max_mailbox: 10, max_int: if(scenario.clock == true, do: 5, else: 5000), max_spawns: 7},
        scenario[:bounds] || %{}
      )
  })

scenario =
  if only_ends do
    scenario
    |> Map.drop([:invariants, :cover, :cover_finally, :finally, :checks])
    |> Map.merge(%{allow_crash: true, skip_generic: ["NoWaitCycle"]})
  else
    scenario
  end

# TS_RANDOM=N: N random runs in place of the exhaustive search
scenario =
  case System.get_env("TS_RANDOM") do
    nil -> scenario
    n -> Map.put(scenario, :search, {:random, runs: String.to_integer(n), depth: 300, seed: 1})
  end

started = System.monotonic_time(:millisecond)
result = GlaPlus.Check.run(scenario)
seconds = (System.monotonic_time(:millisecond) - started) / 1000

verdict =
  case result.kind do
    :pass -> if result.exhaustive, do: "PASS", else: "PASS(not exhaustive)"
    :counterexample -> "COUNTEREXAMPLE #{result.property}"
    kind -> "#{kind |> to_string() |> String.upcase()} #{result.reason || result.property}"
  end
  |> String.replace(~r/\s+/, " ")
  |> String.slice(0, 160)

ends =
  result.terminals && result.terminals |> Enum.map(&inspect(&1, limit: :infinity)) |> Enum.sort()

out = System.get_env("TS_OUT") || Path.join(System.tmp_dir!(), "ts_out")
File.mkdir_p!(out)
suffix = if only_ends, do: ".ends_only", else: ""
base = Path.join(out, "#{name}.#{mode}#{suffix}")
File.write!(base <> ".txt", GlaPlus.Check.format(result))

File.write!(
  base <> ".ends",
  Enum.join(ends || ["unknown: #{result.terminals_reason}"], "\n") <> "\n"
)

IO.puts(
  Enum.join(
    [
      "P#{property} #{name}",
      mode <> suffix,
      verdict,
      result.stats[:distinct] || "-",
      Float.round(seconds, 1),
      if(ends, do: "#{length(ends)} ends", else: "ends unknown")
    ],
    " | "
  )
)
