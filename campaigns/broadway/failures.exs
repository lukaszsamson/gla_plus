alias Campaign.Failures
[src] = System.argv()
ebin = Path.expand("_gla/broadway-failures-ebin")
File.mkdir_p!(ebin)
files = Path.wildcard(Path.join([src, "lib", "**", "*.ex"]))
{:ok, _, _} = Kernel.ParallelCompiler.compile_to_path(files, ebin, return_diagnostics: true)
{:ok, _} = Application.ensure_all_started(:telemetry)
file = Path.join(__DIR__, "failures.ex")
Code.require_file(file)
Code.require_file(Path.join(__DIR__, "pipeline.ex"))
Application.put_env(:broadway, :config_storage, :persistent_term)

single = [{1, :acked}]
lost = [{1, :unacked}]
retried = [{1, :unacked}, {2, :acked}]

for {mode, allowed} <- [
      drain: [single],
      drop: [lost],
      retry: [retried],
      after_ack: [single],
      race: [single, retried]
    ] do
  # The deterministic cases must match exactly. A live race samples
  # just one order. Both orders have separate forced BEAM controls.
  for driver <- [Failures, Campaign.Pipeline] do
    actual =
      Task.await(
        Task.async(fn ->
          result = driver.run(mode)

          receive do
            stray -> raise "stray message #{inspect(stray)}"
          after
            0 -> result
          end
        end),
        10_000
      )

    IO.inspect(actual, label: "BEAM #{inspect(driver)} #{mode}")
    true = actual in allowed
  end

  scenario = %{
    name: "broadway_failures_#{mode}",
    files: [file],
    modules: [
      Broadway.Message,
      Broadway.Acknowledger,
      Broadway.Topology.ProcessorStage,
      Broadway.Topology.Terminator,
      Broadway.Topology.Subscriber
    ],
    ebin: [ebin],
    stubs: %{
      {:telemetry, :span, 3} => {Failures, :span},
      {Broadway.Process, :set_label, 1} => {Failures, :label}
    },
    clients: [c1: {Failures, :run, [mode]}],
    keep_alive: [:c1],
    clock: :quiet,
    observe: {Failures, :observed},
    checks: [
      :no_leftover_processes,
      :no_leftover_monitors,
      :no_leftover_timers,
      :no_stray_messages
    ],
    expect_exit: if(mode == :drain, do: [], else: [spawned1: :killed]),
    finally: [GlaPlus.Laws.result_in(:c1, Enum.map(allowed, &{:ok, &1}))],
    bounds: %{max_int: 1000, max_mailbox: 6, max_stack: 40, max_spawns: 4}
  }

  result = GlaPlus.Check.run(scenario)
  IO.puts(GlaPlus.Check.format(result))
  true = result.kind == :pass and result.exhaustive
  true = Enum.sort(allowed) == Enum.sort(result.terminals)

  if mode in [:drop, :retry] do
    claim = if mode == :drop, do: :acknowledged, else: :single_effect
    negative = GlaPlus.Check.run(%{scenario | finally: [{Failures, claim}]})
    IO.puts(GlaPlus.Check.format(negative))
    true = negative.kind == :counterexample
    true = negative.property == "Campaign.Failures.#{claim}/1"
    ^allowed = negative.terminals
  end
end
