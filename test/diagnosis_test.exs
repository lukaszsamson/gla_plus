defmodule GlaPlus.DiagnosisTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Diagnosis, Scenario}
  alias Fix.Diagnosis, as: Counter

  @moduletag :tlc
  @moduletag timeout: 180_000

  test "the nearest successful order actually reads the first write" do
    s = Scenario.load("examples/counter/lost_update.exs")
    r = Check.run(s)
    output = File.read!(Path.join(r.dir, "MC.out"))
    assert {:ok, report} = Diagnosis.run(r, s)
    assert report.passing == [1, 3, 2, 4]
    assert report.values == ["0", "1", "1", "2"]
    assert report.changed == [{2, 3}]
    assert report.slice == [{1, 4}, {2, 3}]
    text = Diagnosis.format(report)
    assert text =~ "reads 0    (examples/counter/counter.ex:7)"
    assert text =~ "writes 2    (examples/counter/counter.ex:8)"
    assert text =~ "1 reversed pair)"
    html = Diagnosis.HTML.render(%{report | property: "<unsafe>&"}, r)
    assert html =~ "&lt;unsafe&gt;&amp;"
    refute html =~ "<unsafe>"
    assert File.read!(Path.join(r.dir, "MC.out")) == output
    assert {:error, _} = Diagnosis.run(%{r | search: {:random, [runs: 1]}}, s)
  end

  defp example(n) do
    Scenario.new(%{
      name: "diagnosis_key",
      files: ["test/fixtures/diagnosis.ex"],
      servers: [srv: {Counter, %{count: 0, keep: 7}}],
      clients: [
        alice: {Counter, :add, [{:pid, :srv}, 1]},
        bob: {Counter, :add, [{:pid, :srv}, 2]}
      ],
      finally: [{Counter, :counted, [n]}]
    })
  end

  test "two differently sized updates to one key, with a final law" do
    s = example(3)
    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {:ok, report} = Diagnosis.run(r, s)
    assert length(report.changed) == 1
    assert List.last(report.values) == "3"
    assert Diagnosis.format(report) =~ "srv[:count]"
  end

  @tag :full
  test "when the law fails in every order there is no suggested reorder" do
    s = example(4)
    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {:error, "no passing order" <> _} = Diagnosis.run(r, s)
  end

  @tag :full
  test "an independent choice can make the original order pass" do
    s = example(3)

    s = %{
      s
      | clients: s.clients ++ [coin: {Counter, :toss, []}],
        finally: [{Counter, :heads, []}]
    }

    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {:error, "the same call order also passes"} = Diagnosis.run(r, s)
  end

  @tag :full
  test "the viewer accompanies the original counterexample and exit code" do
    Mix.shell(Mix.Shell.IO)

    out =
      ExUnit.CaptureIO.capture_io(fn ->
        args = ["examples/counter/lost_update.exs", "--diagnose-html"]
        assert catch_exit(Mix.Tasks.Gla.Check.run(args)) == {:shutdown, 1}
      end)

    assert out =~ "COUNTEREXAMPLE  NoLostIncrement"
    assert out =~ "Nearest passing execution"
    assert [_, path] = Regex.run(~r/Diagnosis written to (.+\/diagnosis\.html)/, out)
    html = File.read!(path)
    assert html =~ "Failing order"
    assert html =~ "Nearest passing execution in TLC"
    assert html =~ "COUNTEREXAMPLE  NoLostIncrement"
  end
end
