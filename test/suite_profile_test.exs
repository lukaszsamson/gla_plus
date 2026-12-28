defmodule GlaPlus.SuiteProfileTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias GlaPlus.Profile

  @moduletag :tmp_dir

  test "a shared search that falls back carries both sets of timings into the outer profile", %{
    tmp_dir: dir
  } do
    path = Path.join(dir, "calls.tsv")

    {{:timeout, "partial"}, times} =
      Profile.measure(fn ->
        Profile.record(path, dir, "witness.cfg", fn ->
          Profile.phase({:tlc, "witness.cfg", :initial})
          Profile.output("", "\nFinished computing initial states:")
          Profile.phase({:tlc, "witness.cfg", :launch})
          Profile.output("", "\nParsing file MC\nStarting...\nComputed 1 initial")
          Profile.phase(:result)
          {:timeout, "partial"}
        end)
      end)

    assert [_, _, "witness.cfg", "fallback", "timeout" | values] =
             path |> File.read!() |> String.trim_trailing() |> String.split("\t")

    stages = for {{:tlc, _, stage}, us} <- times, do: {stage, us}
    assert Keyword.keys(stages) == [:initial, :search, :launch, :parse, :initial, :search]
    totals = for phase <- Profile.phases(), do: Enum.sum(Keyword.get_values(stages, phase))
    assert Enum.map(values, &String.to_integer/1) == totals
    assert Process.get(Profile) == nil
  end

  test "group by partition and config, counting only launched JVMs", %{tmp_dir: dir} do
    file = Path.join(dir, "calls.tsv")

    File.write!(file, """
    1\ta\tMC.cfg\tfresh\tfinished\t100000\t200000\t300000\t400000\t0\t0
    1\ta\toutcomes.cfg\tshared\tfinished\t0\t0\t0\t100000\t100000\t0
    2\tb\toutcomes.cfg\tfallback\ttimeout\t200000\t0\t0\t200000\t200000\t0
    """)

    report = capture_io(fn -> Mix.Tasks.Gla.Profile.run(["--suite", file]) end)

    assert report =~
             ~r/^all\s+3\s+2\s+1\s+1\s+1\s+0\.300\s+0\.200\s+0\.300\s+0\.700\s+0\.300\s+0\.000\s+1\.800$/m

    assert report =~ ~r/^partition 1\s+2\s+1\s+1\s+0\s+0 /m
    assert report =~ ~r/^config outcomes\.cfg\s+2\s+1\s+1\s+1\s+1 /m
  end
end
