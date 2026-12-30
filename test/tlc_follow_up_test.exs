defmodule GlaPlus.TLCFollowUpTest do
  use ExUnit.Case, async: false

  alias Fix.Laws.{Client, Counter, Props}
  alias GlaPlus.{Check, Comparison, Profile, Scenario, TLC}
  alias GlaPlus.TLC.{FollowUp, Inputs, Output}

  @moduletag :tlc
  @moduletag :full
  @moduletag timeout: 180_000

  setup do
    old =
      for key <- ~w(GLA_SHARE_TLC GLA_FAST_FP GLA_NODE_STEPS GLA_TLA2TOOLS),
          do: {key, System.get_env(key)}

    on_exit(fn ->
      for {key, value} <- old do
        if value, do: System.put_env(key, value), else: System.delete_env(key)
      end
    end)

    System.delete_env("GLA_FAST_FP")
    :ok
  end

  defp counter(opts) do
    Scenario.new(
      Map.merge(
        %{
          name: "follow_counter",
          files: ["test/fixtures/laws.ex"],
          servers: [counter: {Counter, 0}],
          clients: [
            alice: {Client, :increment, [{:pid, :counter}]},
            bob: {Client, :increment, [{:pid, :counter}]}
          ],
          observe: {Props, :counter},
          bounds: %{max_int: 3}
        },
        opts
      )
    )
  end

  defp compare(scenario, config) do
    System.delete_env("GLA_SHARE_TLC")
    stock = Check.run(scenario)
    before = File.read!(Path.join(stock.dir, config <> ".out"))
    System.put_env("GLA_SHARE_TLC", "1")
    {shared, times} = Profile.measure(fn -> Check.run(scenario) end)

    assert stock.kind == :counterexample
    assert Comparison.facts(shared) == Comparison.facts(stock)
    assert for({{:tlc, cfg, :launch}, _} <- times, do: cfg) == ["MC.cfg"]
    assert {:tlc, config <> ".cfg", :initial} in Enum.map(times, &elem(&1, 0))

    # Comparison includes the primary counts. Check the second BFS too,
    # including that the shared run really did skip a second parse.
    second = File.read!(Path.join(shared.dir, config <> ".out"))
    assert before =~ "Semantic processing of module MC"
    refute second =~ "Semantic processing of module MC"
    assert Output.parse(before).stats.generated > 0
    assert Map.delete(Output.parse(second), :raw) == Map.delete(Output.parse(before), :raw)
    assert Path.wildcard(Path.join(shared.dir, "states_*")) == []
    shared
  end

  test "a timed-out follow-up immediately releases the shared input session" do
    System.put_env("GLA_SHARE_TLC", "1")
    dir = Check.prepare!(counter(%{name: "follow_timeout"}))

    TLC.with_follow_up(dir, fn ->
      assert {:finished, _} = TLC.run(dir, input: {dir, 1})
      assert [_] = Path.wildcard(Path.join(dir, "states_*"))

      assert {:timeout, _} =
               TLC.run(dir, input: {dir, 1}, config: "outcomes.cfg", timeout: 0)

      # Still inside the group. The next input should use its own model.
      assert Path.wildcard(Path.join(dir, "states_*")) == []
      refute Process.get({FollowUp, dir})
      assert {:finished, raw} = TLC.run(dir, input: {dir, 2})
      assert Output.outcome(raw) == :no_error
      assert raw =~ "Semantic processing of module MC"
    end)
  end

  @tag :tmp_dir
  test "the helper loads when the working directory contains a classpath separator", %{
    tmp_dir: tmp
  } do
    System.put_env("GLA_SHARE_TLC", "1")
    model = Check.prepare!(counter(%{name: "follow_path"}))
    dir = Path.join(tmp, "project:one")
    File.cp_r!(model, dir)
    jar = Path.join(dir, "tla2tools.jar")
    File.cp!(TLC.jar!(), jar)
    System.put_env("GLA_TLA2TOOLS", jar)

    TLC.with_follow_up(dir, fn ->
      assert {:finished, raw} = TLC.run(dir)
      assert Output.outcome(raw) == :no_error, raw
      assert {:finished, second} = TLC.run(dir, config: "outcomes.cfg")
      assert Output.outcome(second) == :no_error, second
      refute second =~ "Semantic processing of module MC"
    end)
  end

  test "a witness has the same first observation, failing trace and state counts" do
    shared = compare(counter(%{checks: [:one_outcome]}), "witness")
    assert shared.property == "one_outcome"
    assert shared.trace != []
    assert Enum.sort(shared.terminals) == [1, 2]
    raw = File.read!(Path.join(shared.dir, "witness.out"))
    refute FollowUp.valid?("witness.cfg", ~s(<<"GLA_TERMINAL", [i |-> 0]>>), raw)
  end

  test "a failed invariant is removed for the new search of all ends" do
    shared = compare(counter(%{invariants: [{Props, :never_one}]}), "outcomes")
    assert Enum.sort(shared.terminals) == [1, 2]
  end

  test "an input does not inherit reached covers or observations from a previous input" do
    scenarios =
      for {n, i} <- Enum.with_index([0, 1, 0]) do
        %{
          name: "follow_cover_#{i}",
          files: ["test/fixtures/cover.ex"],
          servers: [counter: {Fix.Cover.Counter, n}],
          clients: [alice: {Fix.Cover, :bump, [{:pid, :counter}]}],
          observe: {Fix.Cover, :bumped},
          cover: [busy: {Fix.Cover, :busy}],
          cover_finally: [two: {Fix.Cover, :over, [1]}]
        }
      end

    results = compare_inputs(scenarios, 1)
    assert Enum.map(results, & &1.kind) == [:not_covered, :pass, :not_covered]
  end

  test "a violation between two passing searches has its own trace and terminal set" do
    scenarios =
      for n <- [2, 1, 0] do
        counter(%{
          name: "follow_value_#{n}",
          clients: [alice: {Client, :set, [{:pid, :counter}, n]}],
          invariants: [{Props, :never_one}]
        })
      end

    [first, failed, last] = compare_inputs(scenarios, 1)
    assert first.kind == :pass and first.terminals == [2]
    assert failed.kind == :counterexample and failed.trace != [] and failed.terminals == [1]
    assert last.kind == :pass and last.terminals == [0]
  end

  test "consecutive inputs restore the failed invariant and forget earlier witnesses" do
    failures =
      for {n, i} <- Enum.with_index([1, 1, 2]) do
        counter(%{
          name: "follow_repeat_#{i}",
          clients: [alice: {Client, :set, [{:pid, :counter}, n]}],
          invariants: [{Props, :never_one}]
        })
      end

    witnesses =
      for n <- [0, 1] do
        counter(%{
          name: "follow_race_#{n}",
          servers: [counter: {Counter, n}],
          checks: [:one_outcome]
        })
      end

    scenarios = failures ++ witnesses
    System.delete_env("GLA_SHARE_TLC")
    stock = Enum.map(scenarios, &Check.run/1)

    parse = fn result, config ->
      result.dir
      |> Path.join(config <> ".out")
      |> File.read!()
      |> Output.parse()
      |> Map.delete(:raw)
    end

    second = fn [a, b, _, c, d] ->
      [parse.(a, "outcomes"), parse.(b, "outcomes"), parse.(c, "witness"), parse.(d, "witness")]
    end

    expected = second.(stock)
    System.put_env("GLA_SHARE_TLC", "1")
    {shared, times} = Profile.measure(fn -> Check.run_many(scenarios) end)
    assert Enum.map(shared, &Comparison.facts/1) == Enum.map(stock, &Comparison.facts/1)
    assert second.(shared) == expected
    assert Enum.map(shared, &Enum.sort(&1.terminals)) == [[1], [1], [2], [1, 2], [2, 3]]
    assert for({{:tlc, cfg, :launch}, _} <- times, do: cfg) == ["MC.cfg", "MC.cfg"]
  end

  test "a change of invariant requires a separate initialization" do
    first = counter(%{name: "follow_unchecked"})
    second = counter(%{name: "follow_invariant", invariants: [{Props, :never_one}]})
    assert [%{kind: :pass}, %{kind: :counterexample}] = compare_inputs([first, second], 2)
  end

  test "a changed invariant and a translation refusal separate compatible runs in order" do
    inputs = fn prefix, invariants ->
      for n <- [2, 1] do
        counter(%{
          name: "follow_#{prefix}_#{n}",
          clients: [alice: {Client, :set, [{:pid, :counter}, n]}],
          invariants: invariants
        })
      end
    end

    refused = counter(%{name: "follow_missing", clients: [alice: {Fix.MissingInput, :run, []}]})
    checked = [{Props, :never_one}]

    scenarios =
      inputs.("before", checked) ++
        inputs.("unchecked", []) ++
        [refused] ++ inputs.("after", checked)

    results = compare_inputs(scenarios, 3)

    assert Enum.map(results, & &1.kind) ==
             [:pass, :counterexample, :pass, :pass, :unsupported, :pass, :counterexample]

    assert Enum.map(results, & &1.terminals) == [[2], [1], [2], [1], nil, [2], [1]]
  end

  test "a repeated name, a different source or an ineligible check starts a new group" do
    System.put_env("GLA_SHARE_TLC", "1")
    a = counter(%{name: "a1"})
    b = counter(%{name: "b2"})
    c = counter(%{name: "c3", workers: 2})
    d = counter(%{name: "d4", files: ["test/fixtures/cover.ex"]})
    e = %{d | name: "e5"}

    assert Inputs.groups([a, b, a, c, d, e, a]) == [[a, b], [a], [c], [d, e], [a]]

    System.put_env("GLA_NODE_STEPS", "1")
    reduced = counter(%{name: "nodes", nodes: [here: [:counter, :alice], there: [:bob]]})
    assert Scenario.node_steps?(reduced)
    assert Inputs.groups([a, reduced, b]) == [[a], [reduced], [b]]
  end

  defp compare_inputs(scenarios, launches) do
    System.delete_env("GLA_SHARE_TLC")
    stock = Enum.map(scenarios, &Check.run/1)
    System.put_env("GLA_SHARE_TLC", "1")
    {shared, times} = Profile.measure(fn -> Check.run_many(scenarios) end)
    assert Enum.map(shared, &Comparison.facts/1) == Enum.map(stock, &Comparison.facts/1)
    assert Enum.count(times, &(elem(&1, 0) == {:tlc, "MC.cfg", :launch})) == launches
    shared
  end

  @tag :tmp_dir
  test "a different view, transition or temporal property requires another launch", %{
    tmp_dir: dir
  } do
    cfg = GlaPlus.RunDir.cfg([], ["GlaNoHalt", "GlaTerminalProbe"])
    File.write!(Path.join(dir, "MC.cfg"), cfg)
    path = Path.join(dir, "outcomes.cfg")
    File.write!(path, cfg)
    assert FollowUp.request(dir, "outcomes.cfg")

    for other <- [
          String.replace(cfg, "VIEW view", "VIEW other"),
          String.replace(cfg, "NEXT Next", "NEXT other"),
          String.replace(cfg, "INIT Init", "INIT GlaCoverInit"),
          cfg <> "PROPERTIES\n  Eventual\n",
          String.replace(cfg, "GlaTerminalProbe", "NewInvariant")
        ] do
      File.write!(path, other)
      refute FollowUp.request(dir, "outcomes.cfg")
    end

    System.put_env("GLA_SHARE_TLC", "1")
    refute FollowUp.enabled?(counter(%{workers: 2}))
  end
end
