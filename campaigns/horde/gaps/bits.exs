# mix gla.check campaigns/horde/gaps/bits.exs
# UNSUPPORTED; [0, 1, 0, 1] on the BEAM.
%{
  name: "horde_gap_bits",
  files: ["campaigns/horde/gaps/bits.ex"],
  clients: [c1: {HC.Bits, :run, []}]
}
