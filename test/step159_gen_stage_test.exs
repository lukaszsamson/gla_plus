defmodule GlaPlus.Step159GenStageTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 180_000
  @fixture "test/fixtures/gen_stage.ex"

  defp check(fun) do
    Check.run(%{
      name: "stage_#{fun}",
      files: [@fixture],
      modules: [GenStage, GenStage.Utils, GenStage.Buffer, GenStage.DemandDispatcher],
      clients: [
        alice: {Fix.Stage, :produce, [{:pid, :bob}]},
        bob: {Fix.Stage, fun, [{:pid, :alice}]}
      ],
      nodes: [left: [:alice], right: [:bob]],
      keep_alive: [:alice, :bob],
      observe: {Fix.Stage, :result},
      bounds: %{max_int: 10_000, max_stack: 32, max_spawns: 2}
    })
  end

  test "manual demand delivers two events and disconnect cancels a temporary subscription" do
    r = check(:consume)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [{{:ok, :ok}, {:ok, {1, 2, {:down, :noconnection}}}}]

    dir = Path.join(System.tmp_dir!(), "gla_stage_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    :ok = TwoNodes.compile(dir, [@fixture])
    for _ <- 1..3, do: assert(TwoNodes.run(dir, Fix.Stage, :produce, :consume) in r.terminals)
  end

  test "a manual consumer that forgets the second ask leaves its caller waiting" do
    r = check(:stall)
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
  end
end
