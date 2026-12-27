alias Campaign.Replace
{base, _} = Code.eval_file(Path.join(__DIR__, "replace.exs"))

Map.merge(base, %{
  name: "partition_via",
  clients: [c1: {Replace, :via, []}],
  registry: :source,
  bounds: Map.merge(base.bounds, %{max_spawns: 9, max_timer_fires: 4})
})
