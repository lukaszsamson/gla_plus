# mix gla.check campaigns/horde/gaps/get_env.exs
# UNSUPPORTED; :infinity on the BEAM.
%{
  name: "horde_gap_get_env",
  files: ["campaigns/horde/gaps/get_env.ex"],
  clients: [c1: {HC.GetEnv, :run, []}]
}
