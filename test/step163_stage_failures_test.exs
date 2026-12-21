defmodule GlaPlus.Step163StageFailuresTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 180_000
  @fixture "test/fixtures/stage_failures.ex"
  @stage Fix.StageFailures

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_stage_failures_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    :ok = TwoNodes.compile(dir, [@fixture])
    %{dir: dir}
  end

  defp check(dir, left, right, outcomes, opts \\ []) do
    opts =
      [
        name: "stage_failures_#{left}",
        files: [@fixture],
        modules: [GenStage, GenStage.Utils, GenStage.Buffer, GenStage.DemandDispatcher],
        clients: [alice: {@stage, left, [{:pid, :bob}]}, bob: {@stage, right, [{:pid, :alice}]}],
        nodes: [left: [:alice], right: [:bob]],
        auto_connect: false,
        keep_alive: [:alice, :bob],
        observe: {@stage, :result},
        bounds: %{max_int: 10_000, max_stack: 32, max_spawns: 2}
      ]
      |> Keyword.merge(opts)

    r = Check.run(Map.new(opts))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert Enum.sort(r.terminals) == Enum.sort(outcomes)

    for _ <- 1..3 do
      assert TwoNodes.run(dir, @stage, left, right, auto_connect: false) in outcomes
    end
  end

  test "a producer dying with pending demand cancels a temporary subscription", %{dir: dir} do
    check(dir, :producer_dies, :watch_producer, [{{:ok, :ok}, {:ok, {:down, :killed}}}],
      expect_exit: [spawned1: :killed]
    )
  end

  test "a consumer dying with pending demand is replaced with a fresh subscription", %{dir: dir} do
    # The producer's remote monitor can reach the old consumer before or after it dies.
    outcomes =
      for reason <- [:killed, :noproc] do
        {{:ok, {{:down, reason}, :outstanding_demand}}, {:ok, {true, true, [2]}}}
      end

    check(
      dir,
      :watch_consumer,
      :restart_consumer,
      outcomes,
      bounds: %{max_int: 10_000, max_stack: 32, max_spawns: 3},
      expect_exit: [spawned2: :killed]
    )
  end

  test "a cut can lose an event in flight, then the consumer resubscribes", %{dir: dir} do
    outcomes =
      for before_cut <- [[], [1]] do
        {{:ok, {{:down, :noconnection}, :new_demand}},
         {:ok, {before_cut, {:down, :noconnection}, true, [2]}}}
      end

    check(dir, :cut, :reconnect, outcomes)
  end

  test "buffer_keep :first retains the oldest events after overflow", %{dir: dir} do
    check(dir, :keep_first, :drain, [{{:ok, {2, 2}}, {:ok, [1, 2]}}])
  end

  test "buffer_keep :last retains the newest events after overflow", %{dir: dir} do
    check(dir, :keep_last, :drain, [{{:ok, {2, 2}}, {:ok, [3, 4]}}])
  end
end
