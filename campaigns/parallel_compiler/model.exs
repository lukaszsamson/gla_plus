# mix run campaigns/parallel_compiler/model.exs [later hard soft chain missing]
alias Campaign.CompilerFiles
path = Path.join(__DIR__, "files.ex")
Code.require_file(path)
base = GlaPlus.Scenario.load("campaigns/stdlib_spike/parallel_compiler/chain.exs")

stubs =
  CompilerFiles.diagnostics(base.stubs)
  |> Map.put({Spike.PC, :program, 1}, {CompilerFiles, :program})

labels = if System.argv() == [], do: ~w(later hard soft chain missing), else: System.argv()

results =
  for label <- labels do
    {files, slots, law} = Keyword.fetch!(CompilerFiles.cases(), String.to_existing_atom(label))

    scenario = %{
      base
      | name: "compiler_#{label}",
        files: base.files ++ [path],
        stubs: stubs,
        clients: [c1: {Spike.PC, :compile, [files, slots]}],
        finally: [{CompilerFiles, law, []}],
        checks: [:no_leftover_processes, :no_leftover_timers],
        expect_exit: if(law == :rejected, do: base.expect_exit, else: []),
        timeout: 60
    }

    IO.puts(label)
    result = GlaPlus.Check.run(scenario)
    IO.puts(GlaPlus.Check.format(result))
    result.kind == :pass and result.exhaustive
  end

unless Enum.all?(results), do: System.halt(1)
