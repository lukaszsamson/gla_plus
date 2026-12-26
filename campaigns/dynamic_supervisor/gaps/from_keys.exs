# mix gla.check campaigns/dynamic_supervisor/gaps/from_keys.exs
# Stopped as unsupported before step 193; passes since. DynamicSupervisor of
# Elixir 1.21 calls it (links_snapshot/0) when a child ended before it was
# monitored.
%{
  name: "ds_gap_from_keys",
  files: ["campaigns/dynamic_supervisor/gaps/from_keys.ex"],
  clients: [c1: {DS.FromKeys, :run, []}]
}
