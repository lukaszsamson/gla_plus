# mix gla.check campaigns/supervisor/gaps/two_generators.exs
# Stops as unsupported: "a letrec inside another letrec". On the BEAM the
# result is [1, 2, 3].
here = "campaigns/supervisor/gaps"
ebin = "_gla/supervisor/gap_ebin"
File.mkdir_p!(ebin)

{:ok, :two_generators} =
  :compile.file(~c"#{here}/two_generators", [:debug_info, outdir: String.to_charlist(ebin)])

%{
  name: "sv_gap_two_generators",
  files: ["#{here}/two_generators.ex"],
  ebin: [ebin],
  clients: [c1: {:two_generators, :run, [[[1, 2], [3]]]}],
  finally: [{SV.TwoGenerators, :flat}]
}
