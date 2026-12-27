# mix run --no-compile campaigns/gen_statem/check.exs NAME MODULE sync|async [MUTANT]
# mix run --no-compile campaigns/gen_statem/check.exs FILE      (such lines)
#
# Checks a scenario against the BEAM and prints one line:
#   P<area> name MODULE | mode | verdict | distinct states | seconds | outcomes model/BEAM
# The verdicts: SAME; MODEL LACKS n (outcomes of the BEAM the model does not
# have, seen in two rounds); MODEL ONLY n (the other way round); UNSUPPORTED.
# The outcomes go to $GS_OUT/NAME.MODULE.MODE.txt. With MUTANT (a directory
# made by mutants.exs, with a changed kernel) the BEAM is the one of the
# earlier check of the unchanged kernel, and SURVIVED is printed for SAME.
#
# GS_UPDATE=1: a reaction that nobody asks for has the atom update. The kernel
# handles the timeouts of a callback another way where the code has that atom.
# GS_CLOCK=false: no clock, a timer may fire at any moment. GS_RUNS: how many
# runs on the BEAM.
here = __DIR__
Code.compile_file(Path.join(here, "compare.ex"))
{all, _} = Code.eval_file(Path.join(here, "scenarios.exs"))
out = System.get_env("GS_OUT") || raise "GS_OUT is not set: use one.sh"
File.mkdir_p!(out)

updates = System.get_env("GS_UPDATE") == "1"
clock = System.get_env("GS_CLOCK")
none = MapSet.new()
show = &inspect(&1, limit: :infinity, printable_limit: :infinity, width: 110)

check = fn name, short, signals, mutant ->
  scenario = Map.get(all, String.to_atom(name)) || raise("unknown scenario: #{name}")
  unless signals in ["sync", "async"], do: raise("expected sync or async")
  module = Module.concat(GS, short)
  beam_file = Path.join(out, "#{name}.#{short}.beam")

  scenario =
    if updates,
      do: put_in(scenario, [Access.elem(2), {:a, :unused}], {:keep, [{:timeout, :update, 0}]}),
      else: scenario

  scenario =
    if clock,
      do: update_in(scenario, [Access.elem(4)], &[{:clock, String.to_atom(clock)} | &1]),
      else: scenario

  if mutant do
    File.regular?(Path.join(mutant, "tla/GlaKernel.tla")) || raise "no mutant: #{mutant}"
    System.put_env("GLA_PRIV", mutant)
  else
    System.delete_env("GLA_PRIV")
  end

  modes = [
    signals,
    if(updates, do: "update"),
    if(clock, do: "clock_#{clock}"),
    if(mutant, do: Path.basename(mutant))
  ]

  mode = modes |> Enum.filter(& &1) |> Enum.join("-")
  started_at = System.monotonic_time(:millisecond)
  run = String.replace("gs_#{name}_#{short}_#{mode}", "-", "_")
  result = GS.Compare.model(run, scenario, module, signals, here)
  seconds = (System.monotonic_time(:millisecond) - started_at) / 1000

  model =
    if is_list(result.terminals),
      do:
        MapSet.new(result.terminals, fn
          {:ok, v} -> v
          other -> {:driver, other}
        end)

  beam =
    if mutant || ((signals == "async" or updates or clock != nil) and File.exists?(beam_file)) do
      beam_file |> File.read!() |> :erlang.binary_to_term()
    else
      GS.Compare.jitter()
      runs = String.to_integer(System.get_env("GS_RUNS") || "#{elem(scenario, 4)[:runs] || 60}")
      seen = GS.Compare.beam(scenario, module, runs)
      File.write!(beam_file, :erlang.term_to_binary(seen))
      seen
    end

  beam_set = MapSet.new(Map.keys(beam))
  lacks = if model, do: MapSet.difference(beam_set, model), else: none
  only = if model, do: MapSet.difference(model, beam_set), else: none

  # With a loaded machine a pause of 50 ms can take 100: what the model lacks
  # counts if it is there again in a second, quieter round (20 runs, 4 at once).
  {lacks, noise} =
    if mutant == nil and lacks != none do
      GS.Compare.jitter()
      again = GS.Compare.beam(scenario, module, 20, 4) |> Map.keys() |> MapSet.new()
      {MapSet.intersection(lacks, again), MapSet.difference(lacks, again)}
    else
      {lacks, none}
    end

  differences =
    [{"MODEL LACKS", lacks}, {"MODEL ONLY", only}]
    |> Enum.reject(fn {_, set} -> set == none end)
    |> Enum.map_join(", ", fn {what, set} -> "#{what} #{MapSet.size(set)}" end)

  verdict =
    cond do
      model == nil ->
        "#{result.kind |> to_string() |> String.upcase()} #{result.reason || result.property}"

      differences != "" ->
        differences

      mutant ->
        "SURVIVED"

      true ->
        "SAME"
    end
    |> String.replace(~r/\s+/, " ")
    |> String.slice(0, 250)

  lines =
    ["BEAM (count; * the model lacks it, ? not seen in the second round):"] ++
      for {v, n} <- Enum.sort_by(beam, &(-elem(&1, 1))) do
        mark =
          cond do
            v in lacks -> "*"
            v in noise -> "?"
            true -> " "
          end

        "#{mark} #{n} #{show.(v)}"
      end ++
      ["model only:"] ++
      for(v <- only, do: "  " <> show.(v)) ++
      ["", GlaPlus.Check.format(result)]

  File.write!(Path.join(out, "#{name}.#{short}.#{mode}.txt"), Enum.join(lines, "\n") <> "\n")

  noted = if noise == none, do: "", else: " (#{MapSet.size(noise)} not seen again)"

  IO.puts(
    Enum.join(
      [
        "P#{elem(scenario, 0)} #{name} #{short}",
        mode,
        verdict,
        result.stats[:distinct] || "-",
        Float.round(seconds, 1),
        "#{if model, do: MapSet.size(model), else: "?"}/#{MapSet.size(beam_set)}#{noted}"
      ],
      " | "
    )
  )
end

case System.argv() do
  [file] ->
    for line <- File.stream!(file) do
      case String.split(line) do
        [name, short, signals] -> check.(name, short, signals, nil)
        [name, short, signals, mutant] -> check.(name, short, signals, mutant)
      end
    end

  [name, short, signals | mutant] ->
    check.(name, short, signals, List.first(mutant))
end
