defmodule GlaPlus.Step214NodesTest do
  @moduledoc """
  Terms that name no server, monitors, timers and sends on two nodes
  (test/fixtures/server_refs.ex and server_nodes.ex; docs/STEP41.md, step
  214). Every expectation is what the same function gives on two real nodes,
  here: one pair of nodes runs all of them, one after the other.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelBatch, RealRuns, TwoNodes}
  @compile {:no_warn_undefined, [Fix.ServerNodes, Fix.ServerRefs]}

  @moduletag :tlc
  @moduletag :full
  @moduletag :capture_log
  @moduletag timeout: 600_000
  @fixtures ["test/fixtures/server_refs.ex", "test/fixtures/server_nodes.ex"]

  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)
    for file <- @fixtures, do: GlaPlus.Loader.compile_file(file)
    {:ok, table: ModelBatch.new()}
  end

  # what each row gives on real nodes (their names are :left and :right)
  defp real(table) do
    ModelBatch.fetch(table, :real, fn ->
      dir = Path.join(System.tmp_dir!(), "gla_server_nodes_#{System.unique_integer([:positive])}")
      :ok = TwoNodes.compile(dir, @fixtures)

      try do
        {{:ok, got}, {:ok, :ok}} = RealRuns.two(dir, Fix.ServerNodes, :every, :partner)
        got
      after
        File.rm_rf!(dir)
      end
    end)
  end

  defp model(name, alice, bob) do
    r =
      Check.run(%{
        name: "server_nodes_#{name}",
        files: @fixtures,
        clients: [alice: alice, bob: bob],
        nodes: [left: [:alice], right: [:bob]],
        keep_alive: [:alice, :bob],
        clock: :quiet,
        observe: {GlaPlus.ModelCase, :results},
        bounds: %{max_mailbox: 8, min_int: -1, max_int: 60_000, max_spawns: 2, max_stack: 60}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    Enum.uniq(for t <- r.terminals, {:ok, x} = TwoNodes.norm(t.alice), do: x)
  end

  # the rows with this function
  defp rows(table, fun), do: Enum.filter(real(table), fn {{_, f, _, _}, _} -> f == fun end)

  defp compare([{{mod, fun, [], partner} = row, got}]) do
    result = model(fun, {mod, fun, [{:pid, :bob}]}, {mod, partner, [{:pid, :alice}]})
    [{row, got, result}]
  end

  defp compare([{{mod, fun, _, partner}, _} | _] = rows) do
    args = Enum.map(rows, fn {{^mod, ^fun, args, ^partner}, _} -> args end)
    alice = {Fix.ServerNodes.Batch, fun, [args, {:pid, :bob}]}
    bob = {mod, partner, [{:pid, :alice}]}
    outcomes = model(fun, alice, bob) |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    assert map_size(outcomes) == length(rows)

    for {{_, _, key, _} = row, got} <- rows, do: {row, got, Map.fetch!(outcomes, key)}
  end

  # one outcome, and it is the one of real nodes
  for {fun, n} <- [
        far: 25,
        far_unnamed: 25,
        demonitor_pid: 4,
        demonitor_connected: 4,
        hand_call: 3,
        hand_reply: 2,
        request_twice: 1,
        request_over: 1,
        timers: 1,
        far_ref: 1,
        sends: 1,
        monitors: 1
      ] do
    test "#{fun}: one outcome, that of real nodes", %{table: table} do
      rows = rows(table, unquote(fun))
      assert length(rows) == unquote(n)
      for {row, got, outcomes} <- compare(rows), do: assert({row, outcomes} == {row, [got]})
    end
  end

  # The connection can be there before demonitor/2 is, or the DOWN message
  # that says it cannot be made. Real nodes have shown only that neither is.
  for fun <- [:demonitor_name, :demonitor_nowhere] do
    test "#{fun}: the outcome of real nodes is one of the model's", %{table: table} do
      rows = rows(table, unquote(fun))
      assert length(rows) == 4

      for {{_, _, [opts], _} = row, got, outcomes} <- compare(rows) do
        assert got in outcomes, inspect({row, got, outcomes})
        # with info, a monitor that was there without a connection is false
        assert got == {:info not in opts, :none}
      end
    end
  end
end
