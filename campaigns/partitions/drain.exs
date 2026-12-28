alias Campaign.Resize
{base, _} = Code.eval_file(Path.join(__DIR__, "grow.exs"))

%{
  base
  | name: "partition_drain",
    clients: [c1: {Resize, :run, [:drain]}],
    finally: [{Resize, :recovered}],
    cover_finally: [empty: {Resize, :seen, [:empty]}, restored: {Resize, :seen, [:restored]}],
    bounds: %{base.bounds | max_spawns: 8}
}
