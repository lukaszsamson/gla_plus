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
    assert text =~ "excludes runs that block or loop forever"
    html = Diagnosis.HTML.render(%{report | property: "<unsafe>&"}, r)
    assert html =~ "&lt;unsafe&gt;&amp;"
    refute html =~ "<unsafe>"
    assert html =~ "excludes runs that block or loop forever"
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

  @tag :full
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

  defp branch(mode, law) do
    module = Counter.Counter

    s =
      Scenario.new(%{
        name: "diagnosis_#{mode}",
        allow_crash: mode == :crash,
        files: ["test/fixtures/diagnosis.ex"],
        servers: [srv: {module, 0}],
        clients: [
          alice: {module, :add, [{:pid, :srv}, :inc]},
          bob: {module, :add, [{:pid, :srv}, mode]}
        ],
        invariants: if(mode == :early, do: [{module, law}], else: []),
        finally: if(mode == :early, do: [], else: [{module, law}])
      })

    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    {r, Diagnosis.run(r, s)}
  end

  for mode <- [:nop, :skip] do
    @tag :full
    test "near_#{mode} records passing branches outside the compared calls" do
      {r, {:ok, report}} = branch(unquote(mode), :wrote)
      assert report.excluded != []
      assert report.slice == []

      for text <- [Diagnosis.format(report), Diagnosis.HTML.render(report, r)] do
        assert text =~ "different calls or call counts (passed)"
        refute text =~ "Nearest"
        refute text =~ "none passed"
      end
    end
  end

  @tag :full
  test "coin can pass with the same callers and different requests" do
    assert {_, {:error, "the same caller order also passes" <> _}} = branch(:coin, :good)
  end

  @tag :full
  test "multi-clause reads can use another source location" do
    {_, {:ok, report}} = branch(:inc, :counted)
    assert length(report.changed) == 1
    assert report.excluded == []
    assert Enum.at(report.locations, 2) != hd(report.operations).loc
  end

  @tag :full
  test "an Elixir invariant with coverage tries another mailbox after the first also passes" do
    s = messages(:take, false)

    s = %{
      s
      | clients: [
          alice: {Counter, :post_both, [{:pid, :logger}, {:pid, :reader}, :first]},
          bob: {Counter, :post_both, [{:pid, :logger}, {:pid, :reader}, :second]},
          logger: {Counter, :take, []},
          reader: {Counter, :take, []}
        ],
        finally: [],
        invariants: [{Counter, :ordered}],
        cover: [{Counter, :covered}]
    }

    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {:ok, %{mailbox: "reader"}} = Diagnosis.run(r, s)
  end

  @tag :full
  test "an allowed crash can pass the law without changing the order" do
    assert {r, {:ok, report}} = branch(:crash, :wrote)
    assert report.slice == []

    for text <- [Diagnosis.format(report), Diagnosis.HTML.render(report, r)] do
      assert text =~ "executions ending in an allowed crash (passed)"
      refute text =~ "Nearest"
      refute text =~ "none passed"
    end
  end

  @tag :full
  test "a failure on an allowed crash has no matching successful completion" do
    assert {_, {:error, message}} = branch(:crash, :no_crash)
    assert message =~ "no completed successful run matched"
    assert message =~ "allowed crash (failed)"
    refute message =~ "did not recur"
  end

  @tag :full
  test "an invariant can fail before the final call of a client" do
    assert {_, {:error, message}} = branch(:early, :below_seven)
    assert message =~ "no completed successful run matched"
    assert message =~ "different calls or call counts"
    refute message =~ "did not recur"
  end

  @tag :full
  test "a refused write does not count even if the state equals the requested value" do
    assert {r, {:error, _}} = branch(:guarded, :counted)
    assert Enum.any?(r.trace, &(&1.text =~ ":stale"))
  end

  test "the comparison shares at most fifteen seconds across alternatives" do
    assert Diagnosis.budget(%{timeout: 300}) == 15
    assert Diagnosis.budget(%{timeout: 4}) == 4
  end

  @tag :full
  test "a shared lookup follows the changed key and member follows its deletion" do
    s =
      Scenario.new(%{
        name: "diagnosis_ets",
        files: ["test/fixtures/diagnosis.ex"],
        clients: [
          alice: {Counter, :fill, [{:pid, :bob}]},
          bob: {Counter, :lookup, [{:pid, :alice}]}
        ],
        shared_ets: true,
        finally: [{Counter, :never}]
      })

    ordinary = Check.run(s)
    r = Check.run(s, diagnose: true)
    assert r.kind == :counterexample, Check.format(r)
    assert GlaPlus.Comparison.facts(r) == GlaPlus.Comparison.facts(ordinary)
    assert {:ok, g} = Graph.read(r, s)
    assert [{insert, read}, {delete, member}] = for({from, to, :ets} <- g.edges, do: {from, to})

    # (the first use is the creation of the named table)
    [_new, first, other, removed] =
      for e <- g.events, e.proc == "alice", e.text =~ "has used a table", do: e.id

    assert insert == first
    assert other < read
    assert delete == removed
    assert Enum.at(g.events, read - 1).text =~ ":ets.lookup on :items, key :first"
    assert Enum.at(g.events, member - 1).text =~ ":ets.member on :items, key :first"
    assert Diagnosis.HTML.render(nil, r, g) =~ ":ets.member on :items, key :first"
    refute Graph.format(g) =~ "before reads by"
  end

  @tag :full
  test "in a lost update both lookup_element calls read the same initial row" do
    s =
      Scenario.new(%{
        name: "diagnosis_ets_lost_update",
        files: ["test/fixtures/shared_ets.ex", "test/fixtures/diagnosis.ex"],
        clients: [
          alice: {Fix.ShEts, :bump_owner, [{:pid, :bob}]},
          bob: {Fix.ShEts, :bump_other, [{:pid, :alice}]}
        ],
        shared_ets: true,
        finally: [{Counter, :both_counted}]
      })

    r = Check.run(s, diagnose: true)
    assert r.kind == :counterexample, Check.format(r)
    assert {:ok, g} = Graph.read(r, s)

    assert [first, second | _] =
             for(e <- g.events, e.text =~ ":ets.lookup_element on :cnt", do: e)

    assert first.proc != second.proc
    assert [{origin, :ets}] = Enum.filter(g.parents[first.id], &match?({_, :ets}, &1))
    assert {origin, :ets} in g.parents[second.id]
    assert Enum.at(g.events, origin - 1).proc == "alice"
    text = Graph.format(g)
    assert text =~ "ETS :cnt, key :n last changed at ##{origin} before reads"
    assert text =~ "##{first.id} #{first.proc} (#{first.loc})"
    assert text =~ "##{second.id} #{second.proc} (#{second.loc})"
    refute first.id in Graph.slice(g, second.id)
  end

  defp task_graph(fun) do
    graph(%{
      files: ["test/fixtures/task.ex", "test/fixtures/diagnosis.ex"],
      clients: [alice: {Fix.Task, fun, []}],
      allow_crash: true,
      finally: [{Counter, :never}]
    })
  end

  @tag :full
  test "await follows each worker's reply even when awaited in reverse order" do
    g = task_graph(:two)
    events = Map.new(g.events, &{&1.id, &1})
    replies = for {from, to, :task_reply} <- g.edges, do: {to, events[from].proc}
    assert [b, a] = Enum.sort(replies)
    assert {_, "spawned2"} = b
    assert {_, "spawned1"} = a
    assert Enum.all?(replies, fn {to, _} -> events[to].proc == "alice" end)
    assert Enum.count(g.edges, &match?({_, _, :monitor}, &1)) >= 2
  end

  @tag :full
  test "a trapped Task failure is a DOWN from the worker, not a reply" do
    g = task_graph(:crash_trapped)
    assert [{from, to}] = for({from, to, :task_down} <- g.edges, do: {from, to})
    assert Enum.at(g.events, from - 1).act == "bury"
    assert Enum.at(g.events, to - 1).text =~ ":boom"
    refute Enum.any?(g.edges, &match?({_, _, :task_reply}, &1))
  end

  defp graph(opts) do
    s =
      Scenario.new(
        Map.merge(%{name: "diagnosis_dependencies", files: ["test/fixtures/diagnosis.ex"]}, opts)
      )

    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {:ok, g} = Graph.read(r, s)
    g
  end

  @tag :full
  test "name and persistent term operations show gaps in the trace and viewer" do
    s =
      Scenario.new(%{
        name: "diagnosis_shared",
        files: ["test/fixtures/diagnosis.ex"],
        clients: [alice: {Counter, :shared, []}],
        keep_alive: [:alice],
        finally: [{Counter, :never}]
      })

    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {:ok, g} = Graph.read(r, s)
    assert {1, 2, :registration} in g.edges, Graph.format(g)
    assert {3, 4, :persistent_term} in g.edges, Graph.format(g)
    assert g.gaps == [1, 2, 3, 4], Graph.format(g)
    assert Graph.format(g) =~ "Unresolved origins at steps 1, 2, 3, 4"
    assert Diagnosis.HTML.render(nil, r, g) =~ "Unresolved origin"
  end

  @tag :full
  test "demonitor with info sees the removal of its own monitor" do
    g = graph(%{clients: [alice: {Counter, :unwatch, []}], finally: [{Counter, :seen}]})
    demonitor = Enum.find(g.events, &(&1.text =~ "demonitor"))
    assert {from, :monitor} = List.keyfind(g.parents[demonitor.id], :monitor, 1)
    assert Enum.find(g.events, &(&1.id == from)).act == "bury"
    assert demonitor.id in g.gaps
  end

  test "untracked operations and actions keep a gap even with a process predecessor" do
    ops = ~w(link demonitor monitor start gn_lookup pg_members rg_register future_op)
    pid = {:mv, "alice"}
    ret = ["ret", {:rec, %{"a" => "ok"}}]

    turns =
      [{"run", ret}] ++
        Enum.map(ops, &{"run", ["sys", &1, []]}) ++
        [{"run", ["yield"]}, {"run", ["future"]}, {"started", ret}, {"future", ret}]

    states =
      for {{act, out}, n} <- Enum.with_index(turns, 2) do
        last = {:rec, %{"act" => act, "p" => pid, "out" => out}}
        %{n: n, vars: %{"last" => last}}
      end

    lines = for _ <- turns, do: %{proc: "alice", loc: "", text: ""}
    g = Graph.build([%{vars: %{}} | states], lines, %{})
    assert {1, 2, :order} in g.edges
    assert g.gaps == Enum.to_list(2..length(turns))
  end

  @tag :full
  test "alive? observes the exit of a local peer" do
    g =
      graph(%{
        clients: [alice: {Counter, :alive, [{:pid, :bob}]}, bob: {Counter, :done, []}],
        finally: [{Counter, :seen}]
      })

    assert {1, 2, :exit} in g.edges, Graph.format(g)
  end

  @tag :full
  test "cancel_timer observes the firing of a timer that is no longer live" do
    g =
      graph(%{clients: [alice: {Counter, :cancel, []}], clock: true, finally: [{Counter, :seen}]})

    fire = Enum.find(g.events, &(&1.act == "fire")).id
    cancel = Enum.find(g.events, &(&1.text =~ "cancel_timer")).id
    assert {fire, cancel, :timer} in g.edges, Graph.format(g)
  end

  @tag :full
  test "nodes observes a cut and the retry delivery depends on the reconnect" do
    for {path, edge} <- [
          {"examples/single_holder/split_brain.exs", {5, 6, :connection}},
          {"examples/retry/retry.exs", {10, 12, :connection}}
        ] do
      s = Scenario.load(path)
      assert {:ok, g} = Graph.read(Check.run(s), s)
      assert edge in g.edges, Graph.format(g)
      assert elem(edge, 0) in Graph.slice(g, List.last(g.events).id)
    end
  end

  @tag :full
  test "a call to an already killed process includes the kill and the exit" do
    g =
      graph(%{
        servers: [srv: {Counter.Counter, 0}],
        expect_exit: [srv: :killed],
        clients: [
          killer: {Counter, :die, [{:pid, :srv}]},
          caller: {Counter, :ask, [{:pid, :srv}]}
        ]
      })

    assert {1, 2, :signal} in g.edges
    assert {2, 3, :exit} in g.edges
    assert Graph.slice(g, 3) == MapSet.new(1..3)
  end

  @tag :full
  test "the cut causes the DOWN but the monitor does not cause the cut" do
    g =
      graph(%{
        nodes: [a: [:alice], b: [:bob]],
        clients: [
          alice: {Counter, :wait_for_cut, [{:pid, :bob}]},
          bob: {Counter, :cut_when_ready, [{:pid, :alice}]}
        ],
        keep_alive: [:bob]
      })

    last = List.last(g.events).id
    assert {down, ^last, :message} = Enum.find(g.edges, &match?({_, ^last, :message}, &1))
    assert {cut, ^down, :signal} = Enum.find(g.edges, &match?({_, ^down, :signal}, &1))
    assert Enum.find(g.events, &(&1.id == cut)).text =~ "disconnect"
    refute Enum.any?(g.edges, &match?({_, ^cut, :monitor}, &1))
  end

  @tag :full
  test "a clock-driven call timeout includes the tick" do
    g =
      graph(%{
        files: ["test/fixtures/failed_calls.ex"],
        servers: [srv: {Fix.FailedCalls.Server, 0}],
        clients: [client: {Fix.FailedCalls, :call, [{:pid, :srv}, :no_answer]}],
        bounds: %{max_int: 200, max_call_timeouts: 1},
        clock: :quiet
      })

    assert {4, 5, :clock} in g.edges
  end

  @tag :full
  test "a late DOWN follows the exit of the dead monitor target" do
    g =
      graph(%{
        servers: [srv: {Counter.Counter, 0}],
        expect_exit: [srv: :killed],
        clients: [alice: {Counter, :late, [{:pid, :srv}]}]
      })

    killed = Enum.find(g.events, &(&1.act == "killed")).id
    late = Enum.find(g.events, &(&1.act == "late")).id
    assert {killed, late, :exit} in g.edges, Graph.format(g)
  end

  @tag :full
  test "a remote call that exits with nodedown follows the DOWN back to the disconnect" do
    g =
      graph(%{
        servers: [srv: {Counter.Counter, 0}],
        nodes: [a: [:alice], b: [:srv]],
        clients: [alice: {Counter, :ask_cut, [{:pid, :srv}]}]
      })

    last = List.last(g.events)
    assert last.act == "fardown"
    cut = Enum.find(g.events, &(&1.text =~ "disconnect")).id
    assert cut in Graph.slice(g, last.id), Graph.format(g)
    call = Enum.find(g.events, &(&1.text =~ ":cut" and &1.proc == "alice"))
    assert call.id in g.gaps, Graph.format(g)
    refute last.id in g.gaps
  end
end
