defmodule GlaPlus.Step129MonitorOnItsWayTest do
  @moduledoc """
  A monitor of a process of another node: the request is on its way to
  that node, with and without `async_signals`, also when the process is
  there. So the link between the nodes can take it and the messages ahead
  of it, and the process can end before it arrives (`:noproc`). (Fixture
  `test/fixtures/monitor_on_its_way.ex`; real nodes with
  `GlaPlus.TwoNodes` and `GlaPlus.ThreeNodes`.)

  What the nodes show has to be one of the model's outcomes; where there
  is one outcome the nodes have to show it.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelCase, RealRuns, ThreeNodes, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @fixture "test/fixtures/monitor_on_its_way.ex"

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_monitor_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])
    :ok = ThreeNodes.compile(dir, [])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp check(name, funs, opts) do
    names = Enum.take([:alice, :bob, :carol], length(funs))
    nodes = if length(funs) == 2, do: [:left, :right], else: [:a, :b, :c]

    r =
      Check.run(
        Map.merge(
          %{
            name: "monitor_on_way_#{name}",
            files: [@fixture],
            clients:
              for(
                {who, fun} <- Enum.zip(names, funs),
                do: {who, {Fix.MonitorOnItsWay, fun, for(o <- names, o != who, do: {:pid, o})}}
              ),
            nodes: for({node, who} <- Enum.zip(nodes, names), do: {node, [who]}),
            keep_alive: names,
            observe: {GlaPlus.ModelCase, :results}
          },
          Map.new(opts)
        )
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)

    r
  end

  defp ends(r, n) do
    for t <- r.terminals, uniq: true do
      List.to_tuple(
        for who <- Enum.take([:alice, :bob, :carol], n) do
          {:ok, v} = TwoNodes.norm(t[who])
          v
        end
      )
    end
    |> Enum.sort()
  end

  defp real(dir, funs) do
    for _ <- 1..@trials do
      seen =
        case funs do
          [a, b] -> RealRuns.two(dir, Fix.MonitorOnItsWay, a, b, [])
          _ -> RealRuns.three(dir, Fix.MonitorOnItsWay, funs, [])
        end

      List.to_tuple(for {:ok, v} <- Tuple.to_list(seen), do: v)
    end
  end

  # the same outcomes with and without async_signals, the nodes' among them
  defp same(dir, funs, outcomes) do
    {_, seen} =
      ModelCase.with_peers(
        fn ->
          name = Enum.join(funs, "_")
          assert ends(check(name, funs, []), length(funs)) == outcomes

          assert ends(check(name <> "_async", funs, async_signals: true), length(funs)) ==
                   outcomes
        end,
        fn -> real(dir, funs) end
      )

    assert Enum.uniq(seen) -- outcomes == []
  end

  @tag :full
  test "send, monitor, the link goes: the message can be lost", %{dir: dir} do
    outcomes = [{:noconnection, :got}, {:noconnection, :lost}]
    same(dir, [:sends_watches_cuts, :hears_note], outcomes)
    same(dir, [:casts_watches_cuts, :hears_note], outcomes)
  end

  @tag :full
  test "the process ends before the request arrives: noproc", %{dir: dir} do
    same(dir, [:watches_late, :passes, :ends_worker], [
      {:noproc, :passed, :shutdown},
      {:shutdown, :passed, :shutdown}
    ])
  end

  @tag :full
  test "... the monitor of a request, and of a call", %{dir: dir} do
    outcomes = [
      {1, :passed, :shutdown},
      {:noproc, :passed, :shutdown},
      {:shutdown, :passed, :shutdown}
    ]

    same(dir, [:requests_late, :passes, :ends_server], outcomes)
    same(dir, [:calls_late, :passes, :ends_server], outcomes)
  end

  @tag :full
  test "the request keeps its place among its sender's messages", %{dir: dir} do
    same(dir, [:watches_stops, :ends_one], [{:shutdown, :shutdown}])
    same(dir, [:stops_watches, :ends_one], [{:noproc, :shutdown}, {:shutdown, :shutdown}])
  end

  @tag :full
  test "... and among those to other processes of that node", %{dir: dir} do
    same(dir, [:notes_watches, :passes, :hears_first], [{:shutdown, :passed, :note_first}])
    same(dir, [:large_watches, :passes, :hears_large], [{:shutdown, :passed, :large_first}])
    same(dir, [:watches_notes, :idles, :note_ends], [{:shutdown, :idle, :ended}])
  end

  @tag :full
  test "demonitor while the request is on its way, and after the link has gone", %{dir: dir} do
    same(dir, [:unwatches_cuts, :answers], [{{true, :none, :none}, :told}])
    same(dir, [:cut_unwatches, :answers], [{{false, :none}, :told}, {{true, :none}, :told}])
  end

  @tag :full
  test "a call under way when the link goes", %{dir: dir} do
    same(dir, [:calls_cut, :serves], [{1, 2}, {:nodedown, 1}, {:nodedown, 2}])
  end

  # (the steps of a node taken together: the request is a signal that is
  # looked up when it arrives, as one to a name)
  test "node_steps: :together finds the same ends" do
    funs = [:works_watches, :works_ends]
    apart = check("works", funs, [])
    together = check("works_together", funs, node_steps: :together)
    assert Enum.sort(apart.terminals) == Enum.sort(together.terminals)

    assert ends(apart, 2) == [
             {{3, :noproc}, {:shutdown, 2}},
             {{3, {:shutdown, 2}}, {:shutdown, 2}}
           ]

    if System.get_env("GLA_NODE_STEPS") == nil,
      do: assert(together.stats[:node_steps_first] == nil, Check.format(together))
  end
end
