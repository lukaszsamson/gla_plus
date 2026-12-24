defmodule GlaPlus.DiagnosisTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Diagnosis, Scenario}
  alias GlaPlus.Diagnosis.Graph
  alias Fix.Diagnosis, as: Counter

  @moduletag :tlc
  @moduletag timeout: 180_000

  test "the nearest successful order actually reads the first write" do
    s = Scenario.load("examples/counter/lost_update.exs")
    r = Check.run(s)
    output = File.read!(Path.join(r.dir, "MC.out"))
    assert {:ok, report} = Diagnosis.run(r, s)
    assert {:ok, graph} = Graph.read(r, s)
    assert {2, 3, :call} in graph.edges
    assert {3, resumed, :reply} = Enum.find(graph.edges, &match?({3, _, :reply}, &1))
    assert 2 in Graph.slice(graph, resumed)
    refute 5 in Graph.slice(graph, resumed)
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

  defp example(n, nodes \\ []) do
    Scenario.new(%{
      name: "diagnosis_key",
      nodes: nodes,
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

  defp messages(reader, distributed) do
    Scenario.new(%{
      name: "diagnosis_mail",
      files: ["test/fixtures/diagnosis.ex"],
      nodes: if(distributed, do: [a: [:alice], b: [:bob], c: [:reader]], else: []),
      clients: [
        alice: {Counter, :post, [{:pid, :reader}, :first]},
        bob: {Counter, :post, [{:pid, :reader}, :second]},
        reader: {Counter, reader, []}
      ],
      finally: [{Counter, if(reader == :take, do: :in_order, else: :never), []}]
    })
  end

  @tag :full
  test "a three-node send goes through delivery to the reader" do
    s = messages(:take, true)
    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {:ok, graph} = Graph.read(r, s)
    assert graph.gaps == []
    assert {:ok, report} = Diagnosis.run(r, s)
    assert report.passing == Enum.reverse(report.original)
    html = Diagnosis.HTML.render(report, r, graph)
    assert html =~ "c/reader"
    assert html =~ "signal #"
    assert html =~ "Process timelines"
    assert Diagnosis.format(report) =~ ":first → :second"
    assert Enum.count(graph.edges, &match?({_, _, :signal}, &1)) == 2
    assert Enum.count(graph.edges, &match?({_, _, :message}, &1)) == 2
    assert Graph.format(graph) =~ "c/reader"
    [first | _] = Enum.filter(graph.events, &(&1.act == "receive"))
    slice = Graph.slice(graph, first.id)
    assert Enum.any?(graph.events, &(&1.proc == "bob" and &1.id in slice))
    refute Enum.any?(graph.events, &(&1.proc == "alice" and &1.id in slice))
  end

  @tag :full
  test "selective receive follows the consumed entry" do
    s = messages(:skip, false)
    r = Check.run(s)
    assert {:ok, graph} = Graph.read(r, s)
    [first | _] = Enum.filter(graph.events, &(&1.act == "receive"))
    assert {sender, :message} = List.keyfind(graph.parents[first.id], :message, 1)
    assert List.keymember?(graph.parents[first.id], :order, 1)
    assert Enum.find(graph.events, &(&1.id == sender)).proc == "bob"
  end

  @tag :full
  test "timer delivery and linked monitor cleanup depend on their setup" do
    s =
      Scenario.new(%{
        name: "diagnosis_life",
        files: ["test/fixtures/diagnosis.ex"],
        clients: [alice: {Counter, :watch, []}],
        clock: true,
        async_signals: true,
        finally: [{Counter, :never, []}]
      })

    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {:ok, graph} = Graph.read(r, s)

    for kind <- [:spawn, :monitor, :link, :timer, :exit, :message] do
      assert Enum.any?(graph.edges, &(elem(&1, 2) == kind)),
             inspect({kind, graph.edges, Graph.format(graph)})
    end
  end

  @tag :full
  test "identical deliveries keep their queue positions and cannot suggest a swap" do
    s = messages(:take, false)
    s = %{s | clients: Keyword.put(s.clients, :bob, {Counter, :post, [{:pid, :reader}, :first]})}
    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {graph, {:error, _}} = Diagnosis.analyze(r, s)

    assert [{a, first, :message}, {b, second, :message}] =
             Enum.filter(graph.edges, &match?({_, _, :message}, &1))

    assert a < b and first < second
    assert Diagnosis.HTML.render(nil, r, graph) =~ "Process timelines"
  end

  test "an initial connection has no originating turn" do
    sys = fn links -> %{"sys" => {:rec, %{"conn" => {:set, links}}}} end

    step = fn n, proc, links ->
      last = {:rec, %{"act" => "run", "p" => {:mv, proc}}}
      %{n: n, vars: Map.put(sys.(links), "last", last)}
    end

    initial = %{vars: sys.([:link])}

    states = [
      initial,
      step.(2, "alice", [:link]),
      step.(3, "bob", []),
      step.(4, "bob", [:link]),
      step.(5, "alice", [])
    ]

    lines = for p <- ~w(alice bob bob alice), do: %{proc: p, loc: "", text: ""}
    graph = Graph.build(states, lines, %{})
    refute {1, 2, :connection} in graph.edges
    assert {3, 4, :connection} in graph.edges
  end

  @tag :full
  test "a remote call and reply cross two separate deliveries" do
    s = example(3, a: [:alice, :bob], b: [:srv])
    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {graph, {:ok, report}} = Diagnosis.analyze(r, s)
    assert length(report.changed) == 1
    assert List.last(report.values) == "3"

    for kind <- [:call, :reply] do
      deliveries = for {i, _, ^kind} <- graph.edges, do: i
      assert length(deliveries) == 4
      for i <- deliveries, do: assert(List.keymember?(graph.parents[i], :signal, 1))
    end
  end
end
