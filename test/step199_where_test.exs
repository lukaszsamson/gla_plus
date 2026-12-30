defmodule GlaPlus.Step199WhereTest do
  @moduledoc """
  Where the processes of a run on real nodes wait when the harness gives
  up: `where: true` of `GlaPlus.TwoNodes.run/5` and
  `GlaPlus.ThreeNodes.run/3`, with a short `limit_ms:` first. (With the
  default limit, and for a deadlock of the model:
  test/step96_three_nodes_test.exs.)
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{RealRuns, ThreeNodes, TwoNodes}

  @fixture "test/fixtures/node_waits.ex"
  @mod Fix.NodeWaits
  @opts [where: true]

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
        RealRuns.two(dir, @mod, :done, :done, limit_ms: limit)
      end
    end

    assert_raise ArgumentError, ~r/where/, fn ->
      RealRuns.three(dir, @mod, [:done, :done, :done], where: :yes)
    end
  end

  # What the harness says of a run in which processes wait for ever. On a
  # busy machine one may not be at its wait, or not done, when a short time
  # is over: the run is made again with more of it. `there?` says of a run
  # that every process got to where it was to get.
  defp waits(run, there?) do
    Enum.find([run.(300), run.(3_000)], there?) || run.(20_000)
  end

  defp two(dir, left, right, opts \\ @opts),
    do: &RealRuns.two(dir, @mod, left, right, [limit_ms: &1] ++ opts)

  defp at_receive?(frames), do: match?([{@mod, :in_receive, 1, _} | _], frames)

  defp in_sync?(frames),
    do: is_list(frames) and Enum.any?(frames, &match?({@mod, :in_sync, 1, _}, &1))

  test "a live process without stack frames is not reported as dead", %{dir: dir} do
    ended = {:not_finished, {{:ok, :done}, :none}, %{right: :unavailable}}
    assert waits(two(dir, :done, :no_frames), &(&1 == ended)) == ended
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
    there? = fn {:not_finished, _, where} ->
      in_sync?(where[:left]) and at_receive?(where[:right])
    end

    assert {:not_finished, {:none, :none}, %{left: left, right: right} = where} =
             waits(two(dir, :in_sync, :in_receive), there?)

    assert map_size(where) == 2
    assert_in_sync(left)
    assert [{@mod, :in_receive, 1, line}] = right
    assert is_integer(line)
  end

  test "only the processes without a result; [] for one that was killed", %{dir: dir} do
    ended = {:not_finished, {{:ok, :done}, :none}, %{right: []}}
    assert waits(two(dir, :done, :killed), &(&1 == ended)) == ended
  end

  test "without the option, and when all finish, the result is as before", %{dir: dir} do
    ended = {:not_finished, {{:ok, :done}, :none}}
    assert waits(two(dir, :done, :in_receive, []), &(&1 == ended)) == ended

    assert RealRuns.two(dir, @mod, :done, :done, where: true) == {{:ok, :done}, {:ok, :done}}
  end

  test "the process of a node that was started again", %{dir: dir} do
    # (a limit for a node's stop and start: they are done between two looks)
    opts = [restart: [right: :in_sync]] ++ @opts

    there? =
      &(match?({:not_finished, {{:ok, :done}, _, _}, _}, &1) and in_sync?(elem(&1, 2)[:right]))

    assert {:not_finished, {{:ok, :done}, {:exit, :"$nodedown"}, :none}, %{right: frames} = where} =
             waits(two(dir, :restarts, :in_receive, opts), there?)

    assert map_size(where) == 1
    assert_in_sync(frames)
  end

  test "three nodes; one that is not awaited is left out", %{dir: dir} do
    funs = [:in_receive, :in_sync, :done]
    three = fn opts -> &RealRuns.three(dir, @mod, funs, [limit_ms: &1] ++ opts ++ @opts) end

    there? = fn {:not_finished, results, where} ->
      elem(results, 2) == {:ok, :done} and in_sync?(where[:b])
    end

    assert {:not_finished, {:none, :none, {:ok, :done}}, %{a: a, b: b} = where} =
             waits(three.([]), &(there?.(&1) and at_receive?(elem(&1, 2)[:a])))

    assert map_size(where) == 2
    assert [{@mod, :in_receive, 1, _} | _] = a
    assert_in_sync(b)

    assert {:not_finished, {:not_awaited, :none, {:ok, :done}}, %{b: b} = where} =
             waits(three.(await: [:b, :c]), there?)

    assert map_size(where) == 1
    assert_in_sync(b)
  end
end
