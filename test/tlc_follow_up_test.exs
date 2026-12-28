defmodule GlaPlus.TLCFollowUpTest do
  use ExUnit.Case, async: false

  alias Fix.Laws.{Client, Counter, Props}
  alias GlaPlus.{Check, Comparison, Profile, Scenario}
  alias GlaPlus.TLC.{FollowUp, Output}

  @moduletag :tlc
  @moduletag :full
  @moduletag timeout: 180_000

  setup do
    old = for key <- ~w(GLA_SHARE_TLC GLA_FAST_FP), do: {key, System.get_env(key)}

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
