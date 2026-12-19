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

    scenario = Scenario.new(Map.merge(opts, %{files: [file], name: name}))
    assert Scenario.node_steps?(%{scenario | node_steps: :together})
    # (apart forced, together with GLA_NODE_STEPS unset: two settings in
    # any shell)
    {apart, together, reduced} = Race.run_both(scenario)

    if kind != :cut, do: assert(reduced == :together, Check.format(together))

    case kind do
      :cut ->
        for r <- [apart, together] do
          assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
          assert [%{status: :reached}] = r.cover
        end

      # the known difference: a row of sends to a name of another node
      # goes first until the mailbox bound, where apart finds the crash
      :bound ->
        assert apart.kind == :counterexample and apart.property == "NoCrash", Check.format(apart)

        assert together.kind == :inconclusive and together.reason =~ "mailbox bound",
               Check.format(together)

        assert Race.compare(apart, together) == :bound

      _ ->
        for r <- [apart, together] do
          assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
        end
    end

    if kind != :bound, do: assert(Race.compare(apart, together) == :same)
  end
end
