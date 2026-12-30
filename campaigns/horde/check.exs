# mix run --no-compile campaigns/horde/check.exs NAME [MUTANT_EBIN]      (through one.sh)
#
# Checks one scenario and prints one line:
#   P<number> name | verdict | distinct states | seconds | ends of runs
# The whole report goes to $HORDE_OUT/NAME[.MUTANT].txt.
[name | rest] = System.argv()
here = __DIR__
{all, _} = Code.eval_file(Path.join(here, "scenarios.exs"))
{number, scenario} = Map.get(all, String.to_atom(name)) || raise("unknown scenario: #{name}")
mutant = List.first(rest)

if mutant && Path.wildcard(Path.join(mutant, "*.beam")) == [] do
  raise "no beams in #{mutant}: the original would be checked under the name of the mutant"
end

libs = System.get_env("HORDE_LIBS") || raise "HORDE_LIBS is not set: use one.sh"
tag = if mutant, do: "#{name}.#{Path.basename(mutant)}", else: name
# WINNER=left: of two concurrent writes that of the left node wins (without it, the right one's)
winner = System.get_env("WINNER") || "right"
tag = if winner == "right", do: tag, else: "#{tag}.#{winner}_wins"
stamp = Map.fetch!(%{"right" => :stamp, "left" => :stamp_left}, winner)
{more_files, scenario} = Map.pop(scenario, :more_files, [])

# the beams of Horde's branch main (build_main.sh) in the place of a mutant's
transport = Horde.ClusterTransport.Erlang

{more_files, scenario} =
  if mutant && File.exists?(Path.join(mutant, "#{transport}.beam")),
    do:
      {["main.ex" | more_files],
       Map.update!(scenario, :modules, &[transport, Horde.Registry.LookupError | &1])},
    else: {more_files, scenario}

# The timer of the CRDT's periodic sync is held: the clients do a turn of it
# themselves (HC.Reg.sync/0), as often as the scenario says.
sync_timer =
  Path.join([System.fetch_env!("HORDE_OUT"), "deps/delta_crdt/lib/delta_crdt/causal_crdt.ex"])
  |> File.read!()
  |> String.split("\n")
  |> Enum.find_index(&(&1 =~ "Process.send_after(self(), :sync"))

s = HC.Stubs

scenario =
  Map.merge(
    %{
      name: "horde_" <> String.replace(tag, ".", "_"),
      files:
        for(
          f <- ["stubs.ex", "registry.ex", "supervisor.ex" | more_files],
          do: Path.join(here, f)
        ),
      ebin: List.wrap(mutant) ++ Path.wildcard(Path.join(libs, "*/ebin")),
      nodes: [left: [], right: []],
      shared_ets: true,
      node_steps: :together,
      auto_connect: false,
      clock: :quiet,
      workers: String.to_integer(System.get_env("WORKERS") || "2"),
      timeout: String.to_integer(System.get_env("TLC_TIMEOUT") || "600"),
      timer_budgets: %{"causal_crdt.ex:#{sync_timer + 1}" => 0},
      stubs: %{
        {:telemetry, :execute, 3} => {s, :execute},
        {:rand, :uniform, 1} => {s, :fresh},
        {System, :monotonic_time, 1} => {s, stamp},
        {MerkleMap, :update_hashes, 1} => {s, :identity},
        {MerkleMap, :prepare_partial_diff, 2} => {s, :prepare},
        {MerkleMap, :continue_partial_diff, 3} => {s, :continue},
        {MerkleMap, :put, 3} => {s, :put},
        {MerkleMap, :delete, 2} => {s, :delete}
      }
    },
    Map.delete(scenario, :bounds)
  )
  |> Map.put(
    :bounds,
    Map.merge(
      %{max_int: 1_000_000, max_stack: 48, max_spawns: 8, max_mailbox: 12},
      scenario[:bounds] || %{}
    )
  )

# RANDOM_RUNS=N: N runs chosen at random (TLC's simulation, seed 1) in the place of all runs. It
# can find a counterexample; when it does not, that is no pass.
random = System.get_env("RANDOM_RUNS")

scenario =
  if random,
    do:
      Map.put(scenario, :search, {:random, runs: String.to_integer(random), depth: 2000, seed: 1}),
    else: scenario

tag = if random, do: tag <> ".random", else: tag

t0 = System.monotonic_time(:millisecond)
r = GlaPlus.Check.run(scenario)
seconds = (System.monotonic_time(:millisecond) - t0) / 1000

verdict =
  case r.kind do
    :pass -> if r.exhaustive, do: "PASS", else: "PASS(not exhaustive)"
    :counterexample -> "COUNTEREXAMPLE #{r.property}"
    kind -> "#{kind |> to_string() |> String.upcase()} #{r.reason || r.property}"
  end
  |> String.replace(~r/\s+/, " ")
  |> String.slice(0, 260)

ends = r.terminals && r.terminals |> Enum.map(&inspect(&1, limit: :infinity)) |> Enum.sort()
out = System.fetch_env!("HORDE_OUT")

File.write!(
  Path.join(out, tag <> ".txt"),
  GlaPlus.Check.format(r) <> "\n\nends:\n" <> Enum.join(ends || ["not known"], "\n") <> "\n"
)

IO.puts(
  Enum.join(
    [
      "P#{number} #{tag}",
      verdict,
      r.stats[:distinct] || "-",
      Float.round(seconds, 1),
      if(ends, do: "#{length(ends)} ends", else: "ends unknown")
    ],
    " | "
  )
)
