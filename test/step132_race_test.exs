defmodule GlaPlus.Step132RaceTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Fuzz.Race, Scenario}

  @moduletag :tlc
  @moduletag :race
  @moduletag timeout: 600_000

  for kind <- [:dead, :sleep, :poll, :cut, :bound] do
    test "generated race with a loop: #{kind}" do
      compare(unquote(kind))
    end
  end

  defp compare(kind) do
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "1")
    :rand.seed(:exsss, {seed, 132, :erlang.phash2(kind)})
    name = "race_loop_#{kind}_#{seed}"
    mod = Module.concat(Fix, "Loop#{kind}#{seed}")
    {source, opts} = Race.loop(mod, kind)
    file = Path.join(System.tmp_dir!(), "#{name}_#{System.unique_integer([:positive])}.ex")
    File.write!(file, source)
    on_exit(fn -> File.rm!(file) end)

    scenario = Scenario.new(Map.merge(opts, %{files: [file], name: name, node_steps: :together}))
    assert Scenario.node_steps?(scenario)
    apart = Check.run(%{scenario | name: name <> "_apart", node_steps: :forced_apart})
    together = Check.run(scenario)

    if kind != :cut, do: refute(together.stats[:node_steps_first])

    for r <- [apart, together] do
      case kind do
        :cut ->
          assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
          assert [%{status: :reached}] = r.cover

        :bound ->
          assert r.kind == :inconclusive and r.reason =~ "mailbox bound", Check.format(r)

        _ ->
          assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
      end
    end

    assert apart.exhaustive == together.exhaustive
    assert apart.property == together.property
    assert is_nil(apart.terminals) == is_nil(together.terminals)
    assert Enum.sort(apart.terminals || []) == Enum.sort(together.terminals || [])
    assert apart.cover == together.cover
    assert apart.limits == together.limits
  end
end
