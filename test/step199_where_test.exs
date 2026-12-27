defmodule GlaPlus.Step199WhereTest do
  @moduledoc """
  Where the processes of a run on real nodes wait when the harness gives
  up: `where: true` of `GlaPlus.TwoNodes.run/5` and
  `GlaPlus.ThreeNodes.run/3`, with a short `limit_ms:`. (With the
  default limit, and for a deadlock of the model:
  test/step96_three_nodes_test.exs.)
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{ThreeNodes, TwoNodes}

  @fixture "test/fixtures/node_waits.ex"
  @mod Fix.NodeWaits
  @opts [where: true, limit_ms: 300]

  setup_all do
    dir =
      Path.join(
        System.tmp_dir!(),
        "gla_where_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    :ok = TwoNodes.compile(dir, [])
    :ok = ThreeNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  test "rejects invalid wait options before starting the peers", %{dir: dir} do
    for limit <- [-100, -1, 0.1, :infinity] do
      assert_raise ArgumentError, ~r/limit_ms/, fn ->
        TwoNodes.run(dir, @mod, :done, :done, limit_ms: limit)
      end
    end

    assert_raise ArgumentError, ~r/where/, fn ->
      ThreeNodes.run(dir, @mod, [:done, :done, :done], where: :yes)
    end
  end

  test "a live process without stack frames is not reported as dead", %{dir: dir} do
    assert TwoNodes.run(dir, @mod, :done, :no_frames, @opts) ==
             {:not_finished, {{:ok, :done}, :none}, %{right: :unavailable}}
  end

  defp source(line), do: @fixture |> File.read!() |> String.split("\n") |> Enum.at(line - 1)

  # (sync/0 calls the name server as its last act and has no frame: the
  # line of the caller says that it is in it)
  defp assert_in_sync(frames) do
    assert [{:gen, :do_call, 4, _}, {:gen_server, :call, 3, _}, {@mod, :in_sync, 1, line} | _] =
             frames

    assert source(line) =~ ":global.sync()"
  end

  test "two nodes: a call and a receive, told apart", %{dir: dir} do
    assert {:not_finished, {:none, :none}, %{left: left, right: right} = where} =
             TwoNodes.run(dir, @mod, :in_sync, :in_receive, @opts)

    assert map_size(where) == 2
    assert_in_sync(left)
    assert [{@mod, :in_receive, 1, line}] = right
    assert is_integer(line)
  end

  test "only the processes without a result; [] for one that was killed", %{dir: dir} do
    assert TwoNodes.run(dir, @mod, :done, :killed, @opts) ==
             {:not_finished, {{:ok, :done}, :none}, %{right: []}}
  end

  test "without the option, and when all finish, the result is as before", %{dir: dir} do
    assert TwoNodes.run(dir, @mod, :done, :in_receive, limit_ms: 300) ==
             {:not_finished, {{:ok, :done}, :none}}

    assert TwoNodes.run(dir, @mod, :done, :done, where: true) == {{:ok, :done}, {:ok, :done}}
  end

  test "the process of a node that was started again", %{dir: dir} do
    # (a limit for a node's stop and start: they are done between two looks)
    opts = [restart: [right: :in_sync]] ++ @opts

    assert {:not_finished, {{:ok, :done}, {:exit, :"$nodedown"}, :none}, %{right: frames} = where} =
             TwoNodes.run(dir, @mod, :restarts, :in_receive, opts)

    assert map_size(where) == 1
    assert_in_sync(frames)
  end

  test "three nodes; one that is not awaited is left out", %{dir: dir} do
    funs = [:in_receive, :in_sync, :done]

    assert {:not_finished, {:none, :none, {:ok, :done}}, %{a: a, b: b} = where} =
             ThreeNodes.run(dir, @mod, funs, @opts)

    assert map_size(where) == 2
    assert [{@mod, :in_receive, 1, _} | _] = a
    assert_in_sync(b)

    assert {:not_finished, {:not_awaited, :none, {:ok, :done}}, %{b: b} = where} =
             ThreeNodes.run(dir, @mod, funs, [await: [:b, :c]] ++ @opts)

    assert map_size(where) == 1
    assert_in_sync(b)
  end
end
