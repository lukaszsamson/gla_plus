# elixir -r campaigns/dynamic_supervisor/gaps/flush.ex -e 'IO.inspect(DS.Flush.run())'
# mix gla.check campaigns/dynamic_supervisor/gaps/flush.exs --exhaustive
%{
  name: "ds_gap_flush",
  files: ["campaigns/dynamic_supervisor/gaps/flush.ex"],
  clients: [c1: {DS.Flush, :run, []}],
  finally: [{DS.Flush, :as_on_beam}]
}
