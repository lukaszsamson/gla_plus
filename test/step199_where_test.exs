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

  @moduletag timeout: 900_000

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
  # is over: that run is made again with more of it, and only that one.
  # `places` says where the process of each side is to get. A run in which
  # one is there and reported otherwise fails at once, and so does one that
  # reports a live process as ended (`[]`).
  defp waits(run, places, limits \\ [300, 3_000, 20_000]) do
    result = run.(hd(limits))
    judged = judge(result, places)

    cond do
      Enum.all?(judged, &(&1 == :there)) ->
        result

      :wrong not in judged and tl(limits) != [] ->
        RealRuns.note("not every process was there after #{hd(limits)} ms: #{inspect(result)}")
        waits(run, places, tl(limits))

      true ->
        flunk("""
        after #{hd(limits)} ms, with #{inspect(places)} to be reached:
          #{inspect(result, limit: :infinity)}
        """)
    end
  end

  # (without `where: true` there is nothing about the places)
  defp judge({:not_finished, results}, places),
    do: judge({:not_finished, results, nil}, places)

  defp judge({:not_finished, results, where}, places) do
    for {{side, place}, result} <- Enum.zip(places, Tuple.to_list(results)),
        do: judge(place, result, if(where, do: Map.get(where, side), else: :not_asked))
  end

  defp judge(_, places), do: Enum.map(places, fn _ -> :wrong end)

  defp judge(:done, {:ok, :done}, frames) when frames in [nil, :not_asked], do: :there
  defp judge(:not_awaited, :not_awaited, nil), do: :there
  # (the node was stopped, or that is still to come; and the start after it)
  defp judge(:stopped, {:exit, :"$nodedown"}, _), do: :there
  defp judge(:stopped, :none, frames) when frames != [], do: :early
  defp judge(:in_sync, {:exit, :"$unborn"}, _), do: :early
  defp judge(place, :none, :not_asked) when place != :done, do: :there
  defp judge(:done, :none, :not_asked), do: :early
  defp judge(:killed, :none, []), do: :there
  defp judge(_, :none, []), do: :wrong
  defp judge(:no_frames, :none, :unavailable), do: :there
  # (it has not begun: the harness's own frames are not shown)
  defp judge(_, :none, :unavailable), do: :early

  defp judge(place, :none, [_ | _] = frames) do
    cond do
      place == :in_receive and match?([{@mod, :in_receive, 1, _} | _], frames) -> :there
      place == :in_sync and in?(frames, :in_sync) and not suspends?(frames) -> :there
      place == :in_sync and in?(frames, :in_sync) -> :early
      place in [:in_receive, :no_frames] and in?(frames, :in_receive) -> :wrong
      # (its code is being loaded, or it is on its way)
      true -> :early
    end
  end

  defp judge(_, _, _), do: :wrong

  defp in?(frames, fun), do: Enum.any?(frames, &match?({@mod, ^fun, _, _}, &1))
  # (in_sync/1 suspends the name server before it calls it)
  defp suspends?(frames), do: Enum.any?(frames, &(elem(&1, 0) == :sys))

  defp two(dir, left, right, opts \\ @opts),
    do: &RealRuns.two(dir, @mod, left, right, [limit_ms: &1] ++ opts)

  test "a live process without stack frames is not reported as dead", %{dir: dir} do
    assert waits(two(dir, :done, :no_frames), left: :done, right: :no_frames) ==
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
             waits(two(dir, :in_sync, :in_receive), left: :in_sync, right: :in_receive)

    assert map_size(where) == 2
    assert_in_sync(left)
    assert [{@mod, :in_receive, 1, line}] = right
    assert is_integer(line)
  end

  test "only the processes without a result; [] for one that was killed", %{dir: dir} do
    assert waits(two(dir, :done, :killed), left: :done, right: :killed) ==
             {:not_finished, {{:ok, :done}, :none}, %{right: []}}
  end

  test "without the option, and when all finish, the result is as before", %{dir: dir} do
    assert waits(two(dir, :done, :in_receive, []), left: :done, right: :in_receive) ==
             {:not_finished, {{:ok, :done}, :none}}

    assert RealRuns.two(dir, @mod, :done, :done, where: true) == {{:ok, :done}, {:ok, :done}}
  end

  test "the process of a node that was started again", %{dir: dir} do
    # (a node's stop and start are done between two looks: they take as long
    # as they take, and only then the limit counts on)
    opts = [restart: [right: :in_sync]] ++ @opts
    places = [left: :done, right: :stopped, right: :in_sync]

    assert {:not_finished, {{:ok, :done}, {:exit, :"$nodedown"}, :none}, %{right: frames} = where} =
             waits(two(dir, :restarts, :in_receive, opts), places)

    assert map_size(where) == 1
    assert_in_sync(frames)
  end

  test "three nodes; one that is not awaited is left out", %{dir: dir} do
    funs = [:in_receive, :in_sync, :done]
    three = fn opts -> &RealRuns.three(dir, @mod, funs, [limit_ms: &1] ++ opts ++ @opts) end

    assert {:not_finished, {:none, :none, {:ok, :done}}, %{a: a, b: b} = where} =
             waits(three.([]), a: :in_receive, b: :in_sync, c: :done)

    assert map_size(where) == 2
    assert [{@mod, :in_receive, 1, _} | _] = a
    assert_in_sync(b)

    assert {:not_finished, {:not_awaited, :none, {:ok, :done}}, %{b: b} = where} =
             waits(three.(await: [:b, :c]), a: :not_awaited, b: :in_sync, c: :done)

    assert map_size(where) == 1
    assert_in_sync(b)
  end
end
