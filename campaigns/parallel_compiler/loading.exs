alias Campaign.Loading
base = GlaPlus.Scenario.load("campaigns/stdlib_spike/parallel_compiler/to_path.exs")

stubs =
  base.stubs
  |> Map.delete({Kernel.ParallelCompiler, :load_module, 3})
  |> Map.put({:elixir_compiler, :file, 2}, {Loading, :file})
  |> Map.put({:elixir_utils, :characters_to_list, 1}, {Spike.PC.Stubs, :same})

for {label, files, load} <- [
      {"unused", [:one_a], :load},
      {"consumer", [:needs_a, :one_a], :load},
      {"producer", [:one_a, :needs_a], :load},
      {"two", [:needs_a, :one_a, :needs_a_2], :load},
      {"failed", [:needs_a, :one_a], :skip_load}
    ],
    System.argv() == [] or label in System.argv() do
  loaded = if label == "unused", do: [], else: [{ModA, :loaded}]

  scenario = %{
    base
    | name: "compiler_load_#{label}",
      files: base.files ++ [Path.join(__DIR__, "loading.ex")],
      stubs: Map.put(stubs, {:code, :load_binary, 3}, {Loading, load}),
      clients: [c1: {Loading, :run, [files]}],
      finally:
        if(load == :skip_load,
          do: [{Loading, :ready, []}],
          else: [{Loading, :expected, [loaded]}]
        ),
      shared_ets: true,
      expect_exit: [],
      timeout: 120
  }

  IO.puts(label)
  result = GlaPlus.Check.run(scenario)
  IO.puts(GlaPlus.Check.format(result))

  if label == "failed" do
    true = result.kind == :counterexample and result.property == "Campaign.Loading.ready/1"
  else
    true = result.kind == :pass and result.exhaustive
  end
end
