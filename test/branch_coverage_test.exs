defmodule GlaPlus.BranchCoverageTest do
  use ExUnit.Case, async: false

  alias GlaPlus.{Check, Coverage, Scenario}
  import ExUnit.CaptureIO

  @moduletag :tlc
  @moduletag timeout: 120_000

  defp scenario(fun, arg) do
    %{
      name: "branches_#{fun}",
      files: ["test/fixtures/branch_coverage.ex"],
      clients: [alice: {Fix.BranchCoverage, fun, [arg]}],
      bounds: %{max_int: 3}
    }
  end

  defp seen(report) do
    assert is_nil(report.incomplete), Coverage.format(report)
    for site <- report.sites, do: {site.kind, site.index, site.hit}
  end

  test "counts both paths into the same state and the clause that made the choice" do
    s = scenario(:choose, :both)
    report = Coverage.run(s)

    assert seen(report) == [
             {:clause, 1, true},
             {:branch, 1, true},
             {:branch, 2, true},
             {:branch, 3, false},
             {:clause, 2, false}
           ]

    assert Coverage.format(report) =~ "unseen  test/fixtures/branch_coverage.ex:6"
    assert Coverage.format(report) =~ "Fix.BranchCoverage.choose/1  branch #3 (:c)"
    ordinary = Check.run(s)
    assert ordinary.kind == :pass
    assert Map.take(ordinary.stats, [:generated, :distinct, :depth]) == report.stats
    refute File.read!(Path.join(ordinary.dir, "GlaCode.tla")) =~ "GlaHit"
  end

  @tag :full
  test "callback clauses even in a scenario whose invariant fails" do
    report = Scenario.load("examples/counter/lost_update.exs") |> Coverage.run()
    assert seen(report) == [{:clause, 1, true}, {:clause, 2, true}, {:clause, 3, false}]
    assert Coverage.format(report) =~ "Example.Counter.handle_call/3  clause #3 (:inc)"
  end

  @tag :full
  test "parallel coverage keeps the branches of paths that meet in the same state" do
    s = scenario(:choose, :both)
    serial = Coverage.run(s)
    parallel = Coverage.run(Map.put(s, :workers, 4))
    assert is_nil(serial.incomplete)
    assert parallel == serial
  end

  @tag :full
  test "the guard and the branches inside its body" do
    report = Coverage.run(scenario(:guarded, 2))
    assert is_nil(report.incomplete)

    assert Enum.map(report.sites, &{&1.kind, &1.hit}) |> Enum.sort() ==
             [branch: false, branch: true, clause: false, clause: true]

    assert Enum.any?(report.sites, &(&1.hit and &1.label =~ "(true)"))
  end

  @tag :full
  test "a message can match a pattern but fail its guard and leave only the timeout" do
    assert seen(Coverage.run(scenario(:mailbox, 0))) ==
             [{:receive, 1, false}, {:receive, 2, false}, {:after, 0, true}]

    assert seen(Coverage.run(scenario(:mailbox, :ok))) ==
             [{:receive, 1, false}, {:receive, 2, true}, {:after, 0, false}]
  end

  @tag :full
  test "a receive taking any message still has two alternatives" do
    assert seen(Coverage.run(scenario(:any, :hello))) ==
             [{:receive, 1, true}, {:after, 0, false}]
  end

  @tag :full
  test "two decisions on one line remain distinct" do
    report = Coverage.run(scenario(:same_line, 1))
    assert is_nil(report.incomplete)
    assert length(report.sites) == 4
    assert MapSet.new(for s <- report.sites, s.hit, do: s.index) == MapSet.new([1, 2])
    assert Coverage.format(report) =~ "(decision "
  end

  @tag :full
  test "a spawn records its calling clause" do
    assert seen(Coverage.run(scenario(:worker, :start))) ==
             [{:clause, 1, true}, {:clause, 2, false}]
  end

  @tag :full
  test "a bound stops the report without claiming any miss" do
    report = Coverage.run(scenario(:double, 2))
    text = Coverage.format(report)
    assert text =~ "INCOMPLETE: integer bound exceeded"
    assert text =~ "unknown"
    refute text =~ "unseen"
  end

  @tag :full
  test "reports the compiler diagnostic when an unsupported operation stops coverage" do
    s = scenario(:deadline, 1)
    report = Coverage.run(s)
    assert report.incomplete =~ ":erpc with an absolute timeout"
    assert report.incomplete == Check.run(s).reason
  end

  @tag :full
  @tag :tmp_dir
  test "single-file coverage keeps the original incomplete report", %{tmp_dir: dir} do
    path = Path.join(dir, "overflow.exs")
    File.write!(path, inspect(scenario(:double, 2)))

    out =
      capture_io(fn ->
        assert catch_exit(Mix.Tasks.Gla.Coverage.run([path])) == {:shutdown, 2}
      end)

    assert out =~ "INCOMPLETE: integer bound exceeded"
    refute out =~ path
  end

  @tag :full
  test "the combined counter report counts each clause once" do
    paths = ["examples/counter/lost_update.exs", "examples/counter/repaired.exs"]

    out =
      capture_io(fn -> assert :ok = Mix.Tasks.Gla.Coverage.run(paths ++ ["--workers", "1"]) end)

    assert out =~ "3 of 3 translated alternatives observed within bounds."
    assert length(Regex.scan(~r/^hit  /m, out)) == 3
    refute out =~ "unseen"
  end

  @tag :full
  @tag :tmp_dir
  test "an incomplete scenario preserves later hits and leaves misses unknown", %{tmp_dir: dir} do
    first = Path.join(dir, "overflow.exs")
    second = Path.join(dir, "worker.exs")
    File.write!(first, inspect(scenario(:double, 2)))
    File.write!(second, inspect(scenario(:worker, :start)))

    out =
      capture_io(fn ->
        assert catch_exit(Mix.Tasks.Gla.Coverage.run([first, second])) == {:shutdown, 2}
      end)

    assert out =~ "INCOMPLETE: #{first}: integer bound exceeded"
    assert out =~ ~r/hit  .*worker\/1  clause #1/
    assert out =~ ~r/unknown  .*worker\/1  clause #2/
    assert out =~ "of 4 translated alternatives"
    refute out =~ "unseen"
  end

  @tag :full
  @tag :tmp_dir
  test "a replacement BEAM cannot inherit hits at the same source positions", %{tmp_dir: dir} do
    file = Path.join(dir, "variant.ex")
    scenario = %{name: "variant", files: [file], clients: [alice: {Fix.Variant, :run, [:a]}]}

    inputs =
      Stream.map(["original", "patched"], fn version ->
        File.write!(file, """
        defmodule Fix.Variant do
          def run(:a), do: :#{version}
          def run(:b), do: :other
        end
        """)

        {version, scenario}
      end)

    assert_raise ArgumentError, ~r/Fix.Variant.*different builds.*original.*patched/, fn ->
      Coverage.run_many(inputs)
    end
  end

  test "refuses a random search" do
    s = Map.put(scenario(:double, 1), :search, {:random, runs: 1, depth: 3, seed: 1})
    assert_raise ArgumentError, ~r/search: :exhaustive/, fn -> Coverage.run(s) end
  end
end
