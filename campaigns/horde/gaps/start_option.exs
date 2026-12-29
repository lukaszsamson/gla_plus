# mix gla.check campaigns/horde/gaps/start_option.exs
# UNSUPPORTED; true on the BEAM.
%{
  name: "horde_gap_start_option",
  files: ["campaigns/horde/gaps/start_option.ex"],
  clients: [c1: {HC.StartOption, :run, []}]
}
