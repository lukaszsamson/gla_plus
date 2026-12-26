defmodule GlaPlus.RegressionTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO

  @moduletag :tmp_dir

  test "requires a single scenario and a test path", %{tmp_dir: dir} do
    for args <- [
          ["a.exs", "b.exs", "--export-test", Path.join(dir, "a_test.exs")],
          ["a.exs", "--export-test", Path.join(dir, "a.exs")]
        ] do
      message =
        capture_io(:stderr, fn ->
          assert catch_exit(Mix.Tasks.Gla.Check.run(args)) == {:shutdown, 3}
        end)

      assert message =~ "--export-test needs one scenario"
    end

    assert File.ls!(dir) == []
  end

  test "quotes paths and properties and refuses to replace a file", %{tmp_dir: dir} do
    path = Path.join(dir, ~S|a"#{bad}.exs|)
    file = Path.join(dir, "test/1-example_test.exs")
    result = %GlaPlus.Check{kind: :counterexample, property: ~S|A"#{bad}|}
    assert :ok = GlaPlus.Regression.write!(file, path, result)
    source = File.read!(file)
    assert source =~ inspect("../" <> Path.basename(path))
    assert source =~ inspect("regression for " <> result.property)
    assert source =~ "defmodule GlaPlus1ExampleTest"
    File.write!(file, "existing")
    assert_raise File.Error, fn -> GlaPlus.Regression.write!(file, path, result) end
    assert File.read!(file) == "existing"
  end

  @tag :full
  @tag :tlc
  @tag timeout: 120_000
  test "the exported test fails for a lost increment and passes with the same scenario after repair",
       %{tmp_dir: dir} do
    for name <- ~w(counter.ex counter_props.tla lost_update.exs) do
      File.cp!(Path.join("examples/counter", name), Path.join(dir, name))
    end

    path = Path.join(dir, "lost_update.exs")
    # A random search that finds nothing after the repair would not
    # pass Laws.check!. The exported test must switch to exhaustive.
    File.write!(path, "|> Map.put(:search, {:random, runs: 100, seed: 1})\n", [:append])
    file = Path.join(dir, "test/counter_test.exs")

    out =
      capture_io(fn ->
        assert catch_exit(Mix.Tasks.Gla.Check.run([path, "--export-test", file])) ==
                 {:shutdown, 1}
      end)

    assert out =~ "NoLostIncrement"
    assert out =~ "Wrote an exhaustive regression test"
    assert {failure, status} = run_test(file)
    assert status != 0
    assert failure =~ "NoLostIncrement"
    assert failure =~ "GlaPlus.Laws.Error"

    source = Path.join(dir, "counter.ex")

    fixed =
      File.read!(source)
      |> String.replace(
        "n = GenServer.call(counter, :read)\n    GenServer.call(counter, {:write, n + 1})",
        "GenServer.call(counter, :inc)"
      )

    File.write!(source, fixed)
    {output, status} = run_test(file)
    assert status == 0, output
    assert output =~ "1 passed" or output =~ "1 test, 0 failures"
  end

  @tag :full
  @tag :tlc
  test "an incomplete pass writes no test", %{tmp_dir: dir} do
    file = Path.join(dir, "timer_test.exs")

    capture_io(fn ->
      assert catch_exit(
               Mix.Tasks.Gla.Check.run([
                 "test/fixtures/pending_timer.exs",
                 "--exhaustive",
                 "--export-test",
                 file
               ])
             ) == {:shutdown, 2}
    end)

    refute File.exists?(file)
  end

  defp run_test(file) do
    ebin = Path.join([Mix.Project.build_path(), "lib", "*", "ebin"])

    System.cmd("elixir", ["-pa", ebin, "-e", "ExUnit.start()", "-r", file],
      stderr_to_stdout: true
    )
  end
end
