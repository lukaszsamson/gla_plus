alias Campaign.Batches
[src] = System.argv()
ebin = Path.expand("_gla/broadway-ebin")
File.mkdir_p!(ebin)

files =
  for f <-
        ~w(acknowledger noop_acknowledger caller_acknowledger message process batch_info topology/batcher_stage),
      do: Path.join([src, "lib", "broadway", f <> ".ex"])

Code.compiler_options(no_warn_undefined: [Broadway.Topology.Subscriber])
{:ok, mods, _} = Kernel.ParallelCompiler.compile_to_path(files, ebin, return_diagnostics: true)
{:ok, _} = Application.ensure_all_started(:telemetry)
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

for {mode, expected} <- [
      caller: :once,
      once: :once,
      twice: :duplicate,
      size: {:size, [1, 2]},
      flush: {:flush, [1]},
      expired: {:flush, [1]},
      timeout: {:timeout, [1]},
      partitions: [{:default, 1, :size, [1, 3]}, {:default, 0, :flush, [2]}],
      splitter: [{:a, nil, :size, [4, 6]}, {:b, nil, :flush, [1, 2, 3]}],
      stale: [{:default, nil, :size, [1, 2]}, {:default, nil, :flush, [3]}]
    ] do
  actual = Task.await(Task.async(fn -> Batches.run(mode) end))
  IO.inspect(actual, label: "BEAM #{mode}")
  ^expected = actual

  result =
    GlaPlus.Check.run(%{
      name: "broadway_#{mode}",
      files: [file],
      modules: mods,
      ebin: [ebin],
      stubs: %{
        {:telemetry, :span, 3} => {Batches, :span},
        {Broadway.Process, :set_label, 1} => {Batches, :label}
      },
      clients: [c1: {Batches, :run, [mode]}],
      keep_alive: [:c1],
      clock: :quiet,
      observe: {Batches, :observed},
      checks: [:no_leftover_timers, :no_stray_messages],
      finally: [GlaPlus.Laws.result_in(:c1, ok: if(mode == :twice, do: :once, else: expected))],
      bounds: %{max_int: 1000, max_mailbox: 5, max_stack: 40, max_timer_fires: 2}
    })

  IO.puts(GlaPlus.Check.format(result))

  [^actual] = result.terminals

  if mode == :twice do
    true = result.kind == :counterexample
    true = result.property == "GlaPlus.Laws.Distributed.result_in/3"
  else
    true = result.kind == :pass and result.exhaustive
  end
end
