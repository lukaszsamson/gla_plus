defmodule GlaPlus.ProfileTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias GlaPlus.Profile

  test "TLC progress can span chunks, omit a line or repeat in the same chunk" do
    {:ok, times} =
      Profile.measure(fn ->
        Profile.phase({:tlc, "MC.cfg", :launch})
        Profile.output("", "TLC\nPars")

        Profile.output(
          "TLC\nPars",
          "ing file MC\nParsing file A\nStarting...\nComputed 1 initial"
        )

        Profile.output(" initial", " states...\nError: Invariant\nError: The behavior")
        Profile.output("Error: ", "\nError: more")
        Profile.phase(:result)
      end)

    assert Enum.map(times, &elem(&1, 0)) == [
             :setup,
             {:tlc, "MC.cfg", :launch},
             {:tlc, "MC.cfg", :parse},
             {:tlc, "MC.cfg", :initial},
             {:tlc, "MC.cfg", :search},
             {:tlc, "MC.cfg", :report},
             :result
           ]

    assert Enum.all?(times, fn {_, us} -> us >= 0 end)
    assert Process.get(Profile) == nil
  end

  test "a scenario that cannot be read leaves no profile behind" do
    assert capture_io(:stderr, fn ->
             assert catch_exit(Mix.Tasks.Gla.Profile.run(["missing-profile.exs"])) ==
                      {:shutdown, 3}
           end) =~ "missing-profile.exs"

    assert Process.get(Profile) == nil
  end

  @tag :full
  @tag :tlc
  test "one check times both the violation and its terminal observations" do
    out =
      capture_io(fn ->
        assert catch_exit(Mix.Tasks.Gla.Profile.run(["examples/counter/lost_update.exs"])) ==
                 {:shutdown, 1}
      end)

    assert out =~ "NoLostIncrement"
    assert out =~ "TLC MC.cfg  parse modules"
    assert out =~ "TLC MC.cfg  search"
    assert out =~ "render trace"
    assert out =~ "TLC outcomes.cfg  search"
    assert out =~ ~r/\d+\.\d  total/
  end
end
