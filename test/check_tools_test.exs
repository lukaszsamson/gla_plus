defmodule GlaPlus.CheckToolsTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO

  @moduletag :full
  @moduletag :tlc
  @moduletag timeout: 120_000
  @counter "examples/counter/lost_update.exs"
  @fixed "examples/counter/repaired.exs"

  test "benchmark repeats the actual check and prints the violation" do
    out = capture_io(fn -> Mix.Tasks.Gla.Bench.run([@counter, "--repeat", "2"]) end)
    assert length(Regex.scan(~r/counterexample  NoLostIncrement/, out)) == 2
    assert out =~ "median"
    assert_raise Mix.Error, fn -> Mix.Tasks.Gla.Bench.run([@counter, "--repeat", "0"]) end
  end

  test "the same violation compares equal but a repaired counter differs" do
    assert capture_io(fn -> Mix.Tasks.Gla.Compare.run([@counter, @counter]) end) =~
             "compared results agree"

    out =
      capture_io(fn ->
        assert catch_exit(Mix.Tasks.Gla.Compare.run([@counter, @fixed])) == {:shutdown, 1}
      end)

    assert out =~ "kind\n"
    assert out =~ "trace_length\n"
    assert out =~ "NoLostIncrement"
  end
end
