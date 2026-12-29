# mix gla.check campaigns/horde/gaps/genserver_child.exs
# UNSUPPORTED; 1 on the BEAM.
%{
  name: "horde_gap_genserver_child",
  files: ["campaigns/horde/gaps/genserver_child.ex"],
  clients: [c1: {HC.GenServerChild, :run, []}],
  keep_alive: [:c1]
}
