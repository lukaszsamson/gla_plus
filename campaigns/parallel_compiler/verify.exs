alias GlaPlus.{Check, Scenario}
path = Path.join(__DIR__, "files.ex")
Code.require_file(path)
compiler = Scenario.load("campaigns/stdlib_spike/parallel_compiler/chain.exs")
checker = Scenario.load(Path.join(__DIR__, "checker.exs"))

stubs =
  Campaign.CompilerFiles.diagnostics(compiler.stubs)
  |> Map.reject(fn {{mod, _, _}, _} -> mod == Module.ParallelChecker end)
  |> Map.merge(checker.stubs)
  |> Map.put({Spike.PC, :program, 1}, {Campaign.Verify, :program})

scenario = %{
  checker
  | name: "compiler_verify",
    files: checker.files ++ compiler.files ++ [path],
    modules: checker.modules ++ compiler.modules,
    stubs: stubs,
    clients: [c1: {Campaign.Verify, :compile, [[:one_a]]}],
    finally: [{Campaign.Verify, :checked, []}]
}

two = %{
  checker
  | name: "compiler_checker_two",
    clients: [c1: {Campaign.Verify, :run, [2]}],
    finally: [{Campaign.Verify, :both, [2]}]
}

# At two slots the one-slot property must be refutable.
control = %{two | name: "compiler_checker_control", finally: checker.finally}

for s <- [scenario, checker, two, control] do
  IO.puts(s.name)
  result = Check.run(s)
  IO.puts(Check.format(result))

  if s == control do
    unless result.kind == :counterexample and result.property == "Campaign.Verify.both/2",
      do: System.halt(1)
  else
    unless result.kind == :pass and result.exhaustive, do: System.halt(1)
  end
end
