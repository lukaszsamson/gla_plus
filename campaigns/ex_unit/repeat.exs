alias Campaign.Repeat

{base, _} = Code.eval_file(Path.join(__DIR__, "admission.exs"))

%{
  base
  | name: "ex_unit_repeat",
    files: base.files ++ ["repeat.ex"],
    stubs: Map.put(base.stubs, {ExUnit.Runner, :run_module, 5}, {Repeat, :run_module}),
    clients: [c1: {Repeat, :run, []}],
    finally: [{Repeat, :correct}],
    bounds: %{base.bounds | max_spawns: 9}
}
