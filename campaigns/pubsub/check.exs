alias Campaign.{Bus, LocalPubSub}
[src] = System.argv()
ebin = Path.expand("_gla/pubsub-ebin")
File.mkdir_p!(ebin)

files = [
  Path.join(src, "lib/phoenix/pubsub.ex"),
  Path.join(src, "lib/phoenix/pubsub/supervisor.ex")
]

{:ok, mods, _} = Kernel.ParallelCompiler.compile_to_path(files, ebin, return_diagnostics: true)
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

for {mode, controls} <- [
      death: [death: [:survived]],
      duplicates: [duplicates: [:first, :first, :kept]],
      from: [from: {[:from_peer, :from_peer], [:from_parent, :after_remove]}],
      inflight: [remove_first: [], dispatch_first: [:pending]]
    ] do
  allowed =
    for {order, expected} <- controls do
      actual =
        Task.await(
          Task.async(fn ->
            Process.flag(:trap_exit, true)
            result = LocalPubSub.run(order)
            Supervisor.stop(Bus)
            result
          end)
        )

      IO.inspect(actual, label: "BEAM #{order}")
      ^expected = actual
    end

  scenario = %{
    name: "pubsub_#{mode}",
    files: [file],
    modules: mods,
    ebin: [ebin],
    registry: :source,
    shared_ets: true,
    clients: [c1: {LocalPubSub, :run, [mode]}],
    keep_alive: [:c1],
    expect_exit: if(mode == :death, do: [spawned3: :killed], else: []),
    clock: :quiet,
    observe: {LocalPubSub, :observed},
    checks: [:no_stray_messages],
    finally: [GlaPlus.Laws.result_in(:c1, Enum.map(allowed, &{:ok, &1}))],
    bounds: %{max_int: 5000, max_stack: 40, max_spawns: 4, max_mailbox: 8},
    timeout: 90
  }

  result = GlaPlus.Check.run(scenario)
  IO.puts(GlaPlus.Check.format(result))
  true = result.kind == :pass and result.exhaustive
  true = Enum.sort(result.terminals) == Enum.sort(allowed)

  if mode == :inflight do
    negative =
      GlaPlus.Check.run(%{scenario | name: "pubsub_barrier", finally: [{LocalPubSub, :barrier}]})

    IO.puts(GlaPlus.Check.format(negative))
    true = negative.kind == :counterexample
    true = negative.property == "Campaign.LocalPubSub.barrier/1"
    true = [:pending] in negative.terminals
  end
end
