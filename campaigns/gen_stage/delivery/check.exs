alias Delivery.Swap
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

# {retiring deliveries, backlog at swap, replacement deliveries, backlog
# at the end, {cumulative demand before each emission, final demand}}
split = {[:job_a], 1, [:job_b], 0, {[1], 2}}
drained = {[], 2, [:job_a, :job_b], 0, {[1], 1}}
recovered = {[], 0, [:job_a, :job_b], 0, {[1, 2], 2}}
stale = {[], 0, [:job_a], 1, {[1, 1], 1}}
duplicate = {[:job_a], 1, [:job_a], 0, {[1], 2}}

cases = [
  before: [split],
  after: [drained],
  race: [split, drained],
  recover: [recovered],
  stale: [stale],
  duplicate: [duplicate]
]

for {mode, allowed} <- cases do
  runs = if mode == :race, do: 100, else: 1

  seen =
    for _ <- 1..runs do
      actual = Task.await(Task.async(fn -> Swap.run(mode) end), 10_000)
      true = actual in allowed
      {old, _, new, _, _} = actual
      delivered_once = old ++ new == [:job_a, :job_b]
      ^delivered_once = mode not in [:duplicate, :stale]
      actual
    end

  IO.inspect(Enum.frequencies(seen), label: "BEAM #{mode}")
end

for {mode, allowed} <- cases, mode not in [:before, :after] do
  scenario = %{
    name: "stage_delivery_#{mode}",
    files: [file],
    modules: [GenStage, GenStage.Utils, GenStage.Buffer, GenStage.DemandDispatcher],
    clients: [c1: {Swap, :run, [mode]}],
    keep_alive: [:c1],
    clock: :quiet,
    async_signals: :all,
    observe: {Swap, :observed},
    checks: [:no_leftover_processes, :no_leftover_monitors, :no_stray_messages],
    finally: [{Swap, :once}],
    bounds: %{max_int: 10_000, max_stack: 32, max_spawns: 3, max_mailbox: 6},
    timeout: 90
  }

  result = GlaPlus.Check.run(scenario)

  expected =
    if mode in [:stale, :duplicate] do
      result.kind == :counterexample and result.property == "Delivery.Swap.once/1"
    else
      result.kind == :pass and result.exhaustive
    end

  unless expected and Enum.sort(result.terminals) == Enum.sort(allowed) do
    raise "#{mode} expected #{inspect(allowed)}\n" <> GlaPlus.Check.format(result)
  end

  if result.kind == :counterexample do
    IO.inspect(result.terminals, label: "#{mode} expected counterexample to #{result.property}")
  else
    IO.puts("#{mode}\n" <> GlaPlus.Check.format(result))
  end
end
