defmodule GlaPlus.Step88TwoNodeFuzzTest do
  @moduledoc """
  The two-node model against two real nodes on generated programs
  (`GlaPlus.Fuzz.TwoNode`): `:pg` joins and leaves and what each side
  sees of them, `:global` names with a resolver that notifies, `:global`
  locks on one node or both, and a partition in the middle with
  something done on each side of it.

  What the nodes show has to be one of the model's outcomes. A program
  the model does not finish, or stops at as unsupported, is counted and
  not compared; most have to be compared.

      GLA_FUZZ_NODES=40 GLA_FUZZ_SEED=7 mix test test/step88_two_node_fuzz_test.exs
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelCase, RealRuns, TwoNodes}
  alias GlaPlus.Fuzz.TwoNode

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 3_600_000

  @trials 3

  test "generated two-node programs: what two nodes show is one of the model's outcomes" do
    n = String.to_integer(System.get_env("GLA_FUZZ_NODES") || "6")
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "1")
    :rand.seed(:exsss, {seed, 88, 1})

    dir =
      Path.join(
        System.tmp_dir!(),
        "gla_fuzz_nodes_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    on_exit(fn -> File.rm_rf!(dir) end)

    :ok = TwoNodes.compile(dir, [])

    results =
      for k <- 1..n do
        script = TwoNode.script(4 + rem(k, 3), rem(k, 2))
        mod = Module.concat(Fix, "GenNodes#{seed}x#{k}")
        file = Path.join(dir, "gen_nodes_#{k}.ex")
        File.write!(file, TwoNode.source(mod, script))
        r = TwoNode.model("fuzz_nodes_#{seed}_#{k}", mod, file)

        if r.kind == :pass or {r.kind, r.property} == {:counterexample, "one_outcome"} do
          outcomes = for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})
          :ok = ModelCase.write_fixture(dir, file)
          seen = Enum.uniq(for _ <- 1..@trials, do: RealRuns.two(dir, mod, :left, :right))

          case seen -- outcomes do
            [] -> {:same, length(outcomes)}
            odd -> {:different, script, odd, outcomes}
          end
        else
          {:skipped, script, r.kind, r.property || r.reason}
        end
      end

    different = for {:different, _, _, _} = d <- results, do: d
    skipped = for {:skipped, _, _, _} = s <- results, do: s
    assert different == [], "seed #{seed}: " <> inspect(different, limit: :infinity, pretty: true)

    assert length(skipped) * 2 <= n,
           "seed #{seed}: not compared: " <> inspect(skipped, limit: :infinity, pretty: true)

    if System.get_env("GLA_FUZZ_PRINT") do
      IO.inspect(results, limit: :infinity, label: "two-node programs")
    end

    _ = Check
  end
end
