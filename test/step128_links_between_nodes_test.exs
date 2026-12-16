defmodule GlaPlus.Step128LinksBetweenNodesTest do
  @moduledoc """
  Links between processes of two nodes with `async_signals: true`: each
  end has its own half of a link, and `link/1` and `unlink/1` are on
  their way to the other end like a message. And `Process.exit/2` to a
  process of another node, a signal on its way with and without the
  option; and a node that stops, with it. (Fixture
  `test/fixtures/links_between_nodes.ex`; real nodes with
  `GlaPlus.TwoNodes` and `GlaPlus.ThreeNodes`.)

  What the nodes show has to be one of the outcomes with the option;
  where the model has one outcome the nodes have to show it.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ThreeNodes, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @fixture "test/fixtures/links_between_nodes.ex"
  @async [async_signals: true]
  @bye {:shutdown, :bye}

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_links_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture, "test/fixtures/down_on_its_way.ex"])
    :ok = ThreeNodes.compile(dir, [])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp check(name, mod, funs, opts) do
    names = Enum.take([:alice, :bob, :carol], length(funs))
    nodes = if length(funs) == 2, do: [:left, :right], else: [:a, :b, :c]

    r =
      Check.run(
        Map.merge(
          %{
            name: "links_#{name}#{if opts[:async_signals], do: "_async"}",
            files: ["test/fixtures/#{Macro.underscore(List.last(Module.split(mod)))}.ex"],
            clients:
              for(
                {who, fun} <- Enum.zip(names, funs),
                do: {who, {mod, fun, for(o <- names, o != who, do: {:pid, o})}}
              ),
            nodes: for({node, who} <- Enum.zip(nodes, names), do: {node, [who]}),
            keep_alive: names,
            checks: [:one_outcome]
          },
          Map.new(opts)
        )
      )

    assert (r.kind == :pass and r.exhaustive) or
             {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    r
  end

  # what the functions returned, a tuple for each end of a run
  defp ends(r, n) do
    Enum.sort(
      Enum.uniq(
        for t <- r.terminals do
          List.to_tuple(
            for who <- Enum.take([:alice, :bob, :carol], n) do
              value(TwoNodes.norm(t[who]))
            end
          )
        end
      )
    )
  end

  # (of a node that was stopped: {:exit, :"$nodedown"}, there and here)
  defp value({:ok, v}), do: v
  defp value({:exit, :"$nodedown" = v}), do: v

  defp model(funs, opts \\ [], mod \\ Fix.LinksBetweenNodes),
    do: ends(check(Enum.join(funs, "_"), mod, funs, opts), length(funs))

  defp real(dir, funs, opts \\ []) do
    for _ <- 1..@trials do
      seen =
        case funs do
          [a, b] -> TwoNodes.run(dir, Fix.LinksBetweenNodes, a, b, opts)
          _ -> ThreeNodes.run(dir, Fix.LinksBetweenNodes, funs, opts)
        end

      List.to_tuple(for v <- Tuple.to_list(seen), do: value(v))
    end
  end

  defp among(seen, outcomes),
    do: assert(Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}")

  # the same outcomes with and without the option, the nodes' among them
  defp same(dir, funs, outcomes, opts \\ []) do
    assert model(funs, opts) == outcomes
    assert model(funs, opts ++ @async) == outcomes
    among(real(dir, funs), outcomes)
  end

  # ---- unlink/1 and the exit signal, in the two orders

  test "the worker's end before unlink/1, and after it", %{dir: dir} do
    # alice unlinks when bob has said that the worker is gone: the exit
    # signal was there, or it arrives later and is dropped
    same(dir, [:unlinks_late, :tells], [{{:none, :none}, :told}, {{@bye, :none}, :told}])
    # she has waited for it
    same(dir, [:unlinks_after, :tells], [{{@bye, :none}, :told}])
    # she unlinks and then tells the worker to end
    same(dir, [:unlinks_first, :hears_end], [{:none, :told}])
  end

  test "a link made again is ended by the exit signal of the first one", %{dir: dir} do
    funs = [:relinks, :passes, :ends_behind]

    later = [{{:none, :noproc}, :passed, :told}, {{:shutdown, :noproc}, :passed, :told}]
    again = {{:none, :shutdown}, :passed, :told}
    # (without the option unlink/1 takes the exit signal off its way)
    assert model(funs) == later
    outcomes = model(funs, @async)
    assert outcomes == Enum.sort([again | later])
    among(real(dir, funs), outcomes)
  end

  # ---- the link between the nodes goes

  test "... before bob has heard of unlink/1: he has noconnection", %{dir: dir} do
    funs = [:unlinks_cuts, :hears]
    assert model(funs) == [{{:none, :none}, :none}]
    outcomes = model(funs, @async)
    assert outcomes == [{{:none, :none}, :noconnection}, {{:none, :none}, :none}]
    among(real(dir, funs), outcomes)
  end

  test "... before bob has heard of link/1: he is told nothing", %{dir: dir} do
    funs = [:links_cuts, :hears]
    assert model(funs) == [{:noconnection, :noconnection}]
    outcomes = model(funs, @async)
    assert outcomes == [{:noconnection, :noconnection}, {:noconnection, :none}]
    among(real(dir, funs), outcomes)
  end

  test "... and alice unlinks, or links again, at once", %{dir: dir} do
    funs = [:cut_unlinks, :hears]
    assert model(funs) == [{{:noconnection, :none}, :noconnection}]
    outcomes = model(funs, @async)
    assert outcomes == [{{:noconnection, :none}, :noconnection}, {{:none, :none}, :noconnection}]
    among(real(dir, funs), outcomes)

    same(dir, [:cut_links, :hears], [{{:noconnection, :none}, :noconnection}])
  end

  test "no link between the nodes and none is made", %{dir: dir} do
    never = [auto_connect: false]
    assert model([:apart_links, :idles], never ++ @async) == [{:noconnection, :idle}]

    assert Enum.uniq(real(dir, [:apart_links, :idles], never)) == [{:noconnection, :idle}]

    outcomes = model([:apart_unlinks, :idles], never ++ @async)
    assert outcomes == [{:noconnection, :idle}, {:none, :idle}]
    among(real(dir, [:apart_unlinks, :idles], never), outcomes)
  end

  # ---- the other end is gone

  test "link/1 is on its way when the worker ends: noproc, or its reason", %{dir: dir} do
    same(dir, [:links_late, :ends_it], [{:noproc, :told}, {:shutdown, :told}])
  end

  test "a worker that is gone: noproc, also for one that does not trap exits", %{dir: dir} do
    same(dir, [:links_dead, :dead], [{:noproc, :told}])

    same(dir, [:helper_dead, :dead], [{:noproc, :told}],
      expect_exit: [spawned1: :noproc, spawned2: :noproc]
    )
  end

  # ---- both ends use the link at the same time

  test "both link, one unlinks and ends", %{dir: dir} do
    same(dir, [:helper_both, :links_too], [
      {:ended, :none},
      {:ended, :noproc},
      {:ended, :shutdown}
    ])
  end

  test "both link, both unlink, one links again and ends", %{dir: dir} do
    same(dir, [:helper_again, :unlinks_too], [{:ended, :none}, {:ended, :shutdown}])
  end

  # ---- the exit signal arrives

  test "whether the process traps exits is asked when the signal arrives", %{dir: dir} do
    same(dir, [:traps_late, :tells_only], [
      {@bye, :told},
      {{:shutdown, {:message, @bye}}, :told}
    ])
  end

  test "the reason :kill of a link can be trapped, and stays :kill", %{dir: dir} do
    kill = [expect_exit: [spawned1: :kill, spawned2: :kill]]
    same(dir, [:linked_to_it, :ends_with_kill], [{:kill, :kill}], kill)
    same(dir, [:trapping, :ends_with_kill], [{:kill, :kill}], kill)
  end

  # (the programs of step 124 with a link; what the nodes show is there)
  test "the news of a death is lost with the link, as without the option" do
    for {funs, n} <- [
          {[:told_link, :cuts], 2},
          {[:told_link, :tells], 2},
          {[:helper_links, :cuts_tells], 2},
          {[:helper_links, :normal_tells], 1},
          {[:unlinks, :tells_pongs], 2},
          {[:links_again, :tells], 1}
        ] do
      opts = [expect_exit: [spawned1: :noconnection, spawned2: :noconnection]]
      outcomes = model(funs, opts, Fix.DownOnItsWay)
      assert length(outcomes) == n, inspect({funs, outcomes})
      assert model(funs, opts ++ @async, Fix.DownOnItsWay) == outcomes
    end
  end

  # ---- the node of the other end stops

  test "a node that stops: noconnection, or the reason that was in", %{dir: dir} do
    gone = :"$nodedown"

    for {funs, outcomes, opts} <- [
          {[:stops_linked, :two_workers], [{{:noconnection, :noconnection}, gone}], []},
          {[:stops_told, :tells_waits], [{:noconnection, gone}, {@bye, gone}], []},
          {[:stops_kills, :watched_worker], [{:noconnection, gone}, {:shutdown, gone}],
           [expect_exit: [spawned1: :noconnection, spawned2: :noconnection]]}
        ] do
      assert model(funs, opts) == outcomes
      assert model(funs, opts ++ @async) == outcomes
      among(real(dir, funs), outcomes)
    end
  end

  # ---- Process.exit/2 to a process of another node

  test "an exit signal keeps its place among its sender's messages", %{dir: dir} do
    boom = [expect_exit: [spawned1: :boom]]

    same(
      dir,
      [:exits_between, :takes_three],
      [{:sent, {:shutdown, [:one, {:exit, :boom}, :two]}}],
      boom
    )

    # (the process that has the name ends before the message to the name)
    same(dir, [:exits_then_name_asks, :has_box], [{:ok, :shutdown}])
    # (the last act of a process is ahead of the DOWN of its death)
    same(dir, [:helper_exits, :hears_both], [{:normal, {:exit, :normal}}])
  end

  test "its reasons: :kill, :normal, another", %{dir: dir} do
    killed = [expect_exit: [spawned1: :killed, spawned2: :killed]]
    same(dir, [:exits, :traps_kill], [{:sent, :killed}], killed)
    same(dir, [:exits, :traps_normal], [{:sent, {:shutdown, {:message, :normal}}}])
    same(dir, [:exits, :not_normal], [{:sent, {:shutdown, :lives}}])
    same(dir, [:exits, :not_shutdown], [{:sent, :shutdown}])
    # (the one that is linked to the killed process is told :killed)
    same(dir, [:kills_linked, :stopped], [{:killed, :killed}], killed)
  end

  test "it is lost with the link between the nodes", %{dir: dir} do
    same(dir, [:exits_cuts, :stops_after], [{:cut, :shutdown}, {:cut, {:shutdown, :lives}}])

    never = [auto_connect: false]
    assert model([:exits_apart, :stopped], never) == [{:sent, {:shutdown, :lives}}]
    assert model([:exits_apart, :stopped], never ++ @async) == [{:sent, {:shutdown, :lives}}]

    assert Enum.uniq(real(dir, [:exits_apart, :stopped], never)) == [
             {:sent, {:shutdown, :lives}}
           ]
  end

  test "to a process that is gone: nothing", %{dir: dir} do
    same(dir, [:exits_dead, :dead_pongs], [{:sent, :told}])
  end

  test "a death does not wait for one that is on its way", %{dir: dir} do
    same(dir, [:exits_late, :passes_on, :hears_death], [
      {:sent, :passed, :there},
      {:sent, :passed, {:later, :boom}}
    ])
  end

  test "node_steps: :together falls back, with the same ends", %{dir: dir} do
    funs = [:works_exits, :works_until]
    apart = check("works", Fix.LinksBetweenNodes, funs, [])
    together = check("works_together", Fix.LinksBetweenNodes, funs, node_steps: :together)

    if System.get_env("GLA_NODE_STEPS") == nil,
      do: assert(together.stats[:node_steps_first] != nil, Check.format(together))

    assert Enum.sort(together.terminals) == Enum.sort(apart.terminals)
    outcomes = ends(apart, 2)
    assert outcomes == [{3, :shutdown}, {3, {:shutdown, 2}}]
    among(real(dir, funs), outcomes)
  end

  test "to an alias of a process of another node it is not modelled" do
    r =
      Check.run(%{
        name: "links_exits_alias",
        files: [@fixture],
        clients: [
          alice: {Fix.LinksBetweenNodes, :exits_alias, [{:pid, :bob}]},
          bob: {Fix.LinksBetweenNodes, :gives_alias, [{:pid, :alice}]}
        ],
        nodes: [left: [:alice], right: [:bob]],
        keep_alive: [:alice, :bob]
      })

    assert r.kind == :unsupported and r.reason =~ "to an alias of a process", Check.format(r)
  end
end
