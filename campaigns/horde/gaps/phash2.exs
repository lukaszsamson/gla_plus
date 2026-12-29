# mix gla.check campaigns/horde/gaps/phash2.exs
# UNSUPPORTED; 708 on the BEAM.
%{
  name: "horde_gap_phash2",
  files: ["campaigns/horde/gaps/phash2.ex"],
  clients: [c1: {HC.Phash2, :run, [{:a, 1}]}],
  bounds: %{max_int: 1024}
}
