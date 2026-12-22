defmodule GlaPlus.Step164StageDispatchTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 240_000
  @fixture "test/fixtures/stage_dispatch.ex"

  setup_all do
    Code.compile_file(@fixture)
    :ok
  end

  defp check(mode, dispatcher) do
    Check.run(%{
      name: "stage_dispatch_#{mode}",
      files: [@fixture],
      modules: [GenStage, GenStage.Utils, GenStage.Buffer, dispatcher],
      clients: [alice: {Fix.Dispatch, :pair, [mode]}],
      keep_alive: [:alice],
      observe: {Fix.Dispatch, :result},
      bounds: %{max_int: 10_000, max_stack: 32, max_spawns: 3}
    })
  end

  for {mode, dispatcher, expected} <- [
        {:demand, GenStage.DemandDispatcher, [{1, 2}, {2, 1}]},
        {:broadcast, GenStage.BroadcastDispatcher, [{1, 1}]},
        {:partition, GenStage.PartitionDispatcher, [{2, 1}]}
      ] do
    test "#{mode} with two subscribers asking for one event each" do
      r = check(unquote(mode), unquote(dispatcher))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert Enum.sort(r.terminals) == Enum.map(unquote(expected), &{:ok, &1})
      assert {:ok, apply(Fix.Dispatch, :pair, [unquote(mode)])} in r.terminals
    end
  end

  test "broadcast stalls when only one subscriber asks" do
    r = check(:withhold, GenStage.BroadcastDispatcher)
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
  end

  test "a producer-consumer maps the event before the consumer supervisor starts its child" do
    r =
      Check.run(%{
        name: "stage_pipeline",
        files: [@fixture],
        modules: [
          GenStage,
          GenStage.Utils,
          GenStage.Buffer,
          GenStage.DemandDispatcher,
          ConsumerSupervisor
        ],
        clients: [alice: {Fix.StagePipeline, :run, []}],
        keep_alive: [:alice],
        observe: {Fix.Dispatch, :result},
        bounds: %{max_int: 10_000, max_stack: 32, max_spawns: 4}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [{:ok, {10, 1}}]
    assert {:ok, apply(Fix.StagePipeline, :run, [])} in r.terminals
  end
end
