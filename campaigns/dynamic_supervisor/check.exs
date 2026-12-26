# mix run --no-compile campaigns/dynamic_supervisor/check.exs NAME sync|async [MUTANT_EBIN]
#
# Checks one scenario and prints one line:
#   P<number> name | mode | verdict | distinct states | seconds | ends
# The whole report goes to $DS_OUT/NAME.MODE.txt, the set of ends of the runs
# to $DS_OUT/NAME.MODE.ends (sorted, one a line).
[name, signals | rest] = System.argv()
here = __DIR__
{all, _} = Code.eval_file(Path.join(here, "scenarios.exs"))
{number, scenario} = Map.get(all, String.to_atom(name)) || raise("unknown scenario: #{name}")
unless signals in ["sync", "async"], do: raise("expected sync or async")

# ebin is a search path. A missing replacement would silently run the
# original module under the name of the mutant.
if length(rest) > 1, do: raise("expected at most one mutant directory")
mutant = List.first(rest)

if mutant do
  path = Path.join(mutant, "Elixir.DynamicSupervisor.beam")

  unless match?({:ok, {DynamicSupervisor, _}}, :beam_lib.md5(String.to_charlist(path))) do
    raise "missing or invalid replacement: #{path}"
  end
end

mode = Enum.join([signals | if(mutant, do: [Path.basename(mutant)], else: [])], "-")

# How the processes started during the run (children, or a supervisor that a
# client started) may end without its being a crash. Everything else is a
# NoCrash counterexample; what a scenario expects of others it says itself.
{number_of, scenario} = Map.pop(scenario, :spawns, 9)

started =
  for n <- 1..number_of,
      reason <- [:boom, :nope, :noproc, :killed, :shutdown, {:shutdown, :x}],
      do: {:"spawned#{n}", reason}

raised = for n <- 1..number_of, do: {:"spawned#{n}", {%ArgumentError{message: "no"}, []}}
{exits, scenario} = Map.pop(scenario, :exits, [])

scenario =
  Map.merge(scenario, %{
    name: "ds_#{name}_#{String.replace(mode, "-", "_")}",
    files: [Path.join(here, "client.ex")],
    ebin: List.wrap(mutant),
    async_signals: signals == "async",
    expect_exit: started ++ raised ++ exits,
    observe: {DS.P, :ends},
    timeout: String.to_integer(System.get_env("DS_TLC_TIMEOUT") || "110"),
    bounds:
      Map.merge(
        %{
          max_mailbox: 8,
          min_int: -1,
          max_int: 20_000,
          max_spawns: number_of,
          max_timer_fires: 4
        },
        scenario[:bounds] || %{}
      )
  })

started_at = System.monotonic_time(:millisecond)
result = GlaPlus.Check.run(scenario)
seconds = (System.monotonic_time(:millisecond) - started_at) / 1000

verdict =
  case result.kind do
    :pass -> if result.exhaustive, do: "PASS", else: "PASS(not exhaustive)"
    :counterexample -> "COUNTEREXAMPLE #{result.property}"
    kind -> "#{kind |> to_string() |> String.upcase()} #{result.reason || result.property}"
  end
  |> String.replace(~r/\s+/, " ")
  |> String.slice(0, 300)

ends =
  result.terminals && result.terminals |> Enum.map(&inspect(&1, limit: :infinity)) |> Enum.sort()

out = System.get_env("DS_OUT") || raise "DS_OUT is not set: use one.sh"
File.mkdir_p!(out)
base = Path.join(out, "#{name}.#{mode}")
File.write!(base <> ".txt", GlaPlus.Check.format(result))

File.write!(
  base <> ".ends",
  Enum.join(ends || ["unknown: #{result.terminals_reason}"], "\n") <> "\n"
)

IO.puts(
  Enum.join(
    [
      "P#{number} #{name}",
      mode,
      verdict,
      result.stats[:distinct] || "-",
      Float.round(seconds, 1),
      if(ends, do: "#{length(ends)} ends", else: "ends unknown")
    ],
    " | "
  )
)
