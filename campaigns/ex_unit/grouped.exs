alias Campaign.Grouped
{base, _} = Code.eval_file(Path.join(__DIR__, "admission.exs"))

Map.merge(base, %{
  name: "ex_unit_grouped",
  files: base.files ++ ["suite.ex"],
  clients: [c1: {Grouped, :run, [:database]}],
  finally: [{Grouped, :exclusive}],
  cover_finally: [{Grouped, :parallel}]
})
