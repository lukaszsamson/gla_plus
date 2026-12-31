defmodule GlaPlus.Step128LinksBetweenNodesTest do
  @moduledoc """
  Links between processes of two nodes, with and without
  `async_signals: true`: each end has its own half of a link, and
  `link/1` and `unlink/1` are on their way to the other end like a
  message. And `Process.exit/2` to a process of another node, a signal
  on its way; and a node that stops, with the option. (Fixture
  `test/fixtures/links_between_nodes.ex`; real nodes with
  `GlaPlus.TwoNodes` and `GlaPlus.ThreeNodes`.)

  The model has the same outcomes with and without the option. What the
  nodes show has to be one of them; where there is one outcome the nodes
  have to show it.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelCase, RealRuns, ThreeNodes, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @fixture "test/fixtures/links_between_nodes.ex"
  @async [async_signals: true]
  @bye {:shutdown, :bye}

  setup_all do
    dir = GlaPlus.Fuzz.Race.tmp_dir("gla_links")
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
            observe: {GlaPlus.ModelCase, :results}
          },
          Map.new(opts)
        )
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)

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
  # (a function that raised or exited: no outcome of a program here)
  defp value({kind, reason}), do: {:failed, kind, reason}

  defp model(funs, opts, mod \\ Fix.LinksBetweenNodes),
    do: ends(check(Enum.join(funs, "_"), mod, funs, opts), length(funs))

  defp real(dir, funs, opts \\ []) do
    for _ <- 1..@trials do
      seen =
        case funs do
          [a, b] -> RealRuns.two(dir, Fix.LinksBetweenNodes, a, b, [where: true] ++ opts)
          _ -> RealRuns.three(dir, Fix.LinksBetweenNodes, funs, [where: true] ++ opts)
        end

      case seen do
        # (as it is, with where each process waits: it is no outcome)
        {:not_finished, _results, _where} -> seen
        _ -> List.to_tuple(for v <- Tuple.to_list(seen), do: value(v))
      end
    end
  end

  # Both runners send :go in side order. The processes can run in any order.
  defp among(seen, outcomes, funs, tlc, opts) do
    sides = if length(funs) == 2, do: [:left, :right], else: [:a, :b, :c]

    RealRuns.among(seen, outcomes,
      scenario: Fix.LinksBetweenNodes,
      go_sends: Enum.zip(sides, funs),
      peer_options: [where: true] ++ opts,
      tlc: tlc
    )
  end

  # the same outcomes with and without the option, the nodes' among them
  defp same(dir, funs, outcomes, opts \\ []) do
    peer_opts = Keyword.take(opts, [:auto_connect])

    {_, seen} =
      ModelCase.with_peers(
        fn -> both_models(funs, opts, outcomes) end,
        fn -> real(dir, funs, peer_opts) end
      )

    among(seen, outcomes, funs, :with_peers, peer_opts)
  end

  defp both_models(funs, opts, outcomes) do
    assert model(funs, opts) == outcomes
    assert model(funs, opts ++ @async) == outcomes
  end

  test "an unexpected relink outcome keeps the trial and the node assignments" do
    funs = [:relinks, :passes, :ends_behind]
    expected = {{:none, :shutdown}, :passed, :told}
    unexpected = {{:shutdown, :shutdown}, :passed, :told}

    error =
      assert_raise ExUnit.AssertionError, fn ->
        among([expected, unexpected, unexpected], [expected], funs, :before_peers, [])
      end

    message = error.message
    assert message =~ "Elixir #{System.version()}, OTP #{System.otp_release()}"
    assert message =~ "scenario: Fix.LinksBetweenNodes"
    assert message =~ "go_sends: [a: :relinks, b: :passes, c: :ends_behind]"
    assert message =~ "tlc: :before_peers"
    assert message =~ "Process interleaving was not recorded"
    assert message =~ "trial 2: #{inspect(unexpected)}"
    assert message =~ "trial 3: #{inspect(unexpected)}"
    assert message =~ "the model has:\n  #{inspect(expected)}"
  end

  # ---- unlink/1 and the exit signal, in the two orders

  @tag :full
  test "the worker's end before unlink/1, and after it", %{dir: dir} do
    # alice unlinks when bob has said that the worker is gone: the exit
    # signal was there, or it arrives later and is dropped
    same(dir, [:unlinks_late, :tells], [{{:none, :none}, :told}, {{@bye, :none}, :told}])
    # she has waited for it
    same(dir, [:unlinks_after, :tells], [{{@bye, :none}, :told}])
    # she unlinks and then tells the worker to end
    same(dir, [:unlinks_first, :hears_end], [{:none, :told}])
  end

  @tag :full
  test "a link made again is ended by the exit signal of the first one", %{dir: dir} do
    funs = [:relinks, :passes, :ends_behind]

    outcomes = [
      {{:none, :noproc}, :passed, :told},
      {{:none, :shutdown}, :passed, :told},
      {{:shutdown, :noproc}, :passed, :told}
    ]

    # Keep this three-node trial separate from TLC: under load it once
    # showed a result the model did not have (step 206).
    both_models(funs, [], outcomes)
    among(real(dir, funs), outcomes, funs, :before_peers, [])
  end

  @tag :full
  test "an exit dropped between unlink and relink cannot end the new link", %{dir: dir} do
    same(dir, [:relinks_after_down, :passes, :ends_behind], [
      {{:none, :noproc}, :passed, :told},
      {{:shutdown, :noproc}, :passed, :told}
    ])
  end

  # ---- the link between the nodes goes

  @tag :full
  test "... before bob has heard of unlink/1: he has noconnection", %{dir: dir} do
    same(dir, [:unlinks_cuts, :hears], [{{:none, :none}, :noconnection}, {{:none, :none}, :none}])
  end

  @tag :full
  test "... before bob has heard of link/1: he is told nothing", %{dir: dir} do
    outcomes = [{:noconnection, :noconnection}, {:noconnection, :none}]
    same(dir, [:links_cuts, :hears], outcomes)
    # (a monitor of him after it does not wait for the link to be there)
    same(dir, [:links_watches_cuts, :hears], outcomes)
  end

  @tag :full
  test "... and alice unlinks, or links again, at once", %{dir: dir} do
    same(dir, [:cut_unlinks, :hears], [
      {{:noconnection, :none}, :noconnection},
      {{:none, :none}, :noconnection}
    ])

    same(dir, [:cut_links, :hears], [{{:noconnection, :none}, :noconnection}])
  end

  @tag :full
  test "... and others of the node can be told before the noconnection is in", %{dir: dir} do
    outcomes = [{:ok, {:shutdown, :noconnection}}, {:ok, {:shutdown, :told}}]
    same(dir, [:has_crowd, :cuts_and_tells], outcomes, expect_exit: [spawned1: :noconnection])
  end

  @tag :full
  test "no link between the nodes and none is made", %{dir: dir} do
    never = [auto_connect: false]

    for {funs, outcomes} <- [
          {[:apart_links, :idles], [{:noconnection, :idle}]},
          {[:apart_unlinks, :idles], [{:noconnection, :idle}, {:none, :idle}]}
        ] do
      same(dir, funs, outcomes, never)
    end
  end

  # ---- the other end is gone

  @tag :full
  test "link/1 is on its way when the worker ends: noproc, or its reason", %{dir: dir} do
    same(dir, [:links_late, :ends_it], [{:noproc, :told}, {:shutdown, :told}])
  end

  @tag :full
  test "a worker that is gone: noproc, also for one that does not trap exits", %{dir: dir} do
    same(dir, [:links_dead, :dead], [{:noproc, :told}])

    same(dir, [:helper_dead, :dead], [{:noproc, :told}],
      expect_exit: [spawned1: :noproc, spawned2: :noproc]
    )
  end

  # ---- both ends use the link at the same time

  @tag :full
  test "both link, one unlinks and ends", %{dir: dir} do
    same(dir, [:helper_both, :links_too], [
      {:ended, :none},
      {:ended, :noproc},
      {:ended, :shutdown}
    ])
  end

  @tag :full
  test "both link, both unlink, one links again and ends", %{dir: dir} do
    same(dir, [:helper_again, :unlinks_too], [{:ended, :none}, {:ended, :shutdown}])
  end

  # ---- the exit signal arrives

  @tag :full
  test "whether the process traps exits is asked when the signal arrives", %{dir: dir} do
    same(dir, [:traps_late, :tells_only], [
      {@bye, :told},
      {{:shutdown, {:message, @bye}}, :told}
    ])
  end

  @tag :full
  test "the reason :kill of a link can be trapped, and stays :kill", %{dir: dir} do
    kill = [expect_exit: [spawned1: :kill, spawned2: :kill]]
    same(dir, [:linked_to_it, :ends_with_kill], [{:kill, :kill}], kill)
    same(dir, [:trapping, :ends_with_kill], [{:kill, :kill}], kill)
  end

  # (the programs of step 124 with a link; what the nodes show is there)
  @tag :full
  test "the news of a death is lost with the link between the nodes" do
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

  @tag :full
  test "a node that stops: noconnection, or the reason that was in", %{dir: dir} do
    gone = :"$nodedown"

    for {funs, outcomes, opts} <- [
          {[:stops_linked, :two_workers], [{{:noconnection, :noconnection}, gone}], []},
          {[:stops_told, :tells_waits], [{:noconnection, gone}, {@bye, gone}], []},
          {[:stops_kills, :watched_worker], [{:noconnection, gone}, {:shutdown, gone}],
           [expect_exit: [spawned1: :noconnection, spawned2: :noconnection]]}
        ] do
      same(dir, funs, outcomes, opts)
    end
  end

  # ---- Process.exit/2 to a process of another node

  @tag :full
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

  @tag :full
  test "its reasons: :kill, :normal, another", %{dir: dir} do
    killed = [expect_exit: [spawned1: :killed, spawned2: :killed]]
    same(dir, [:exits, :traps_kill], [{:sent, :killed}], killed)
    same(dir, [:exits, :traps_normal], [{:sent, {:shutdown, {:message, :normal}}}])
    same(dir, [:exits, :not_normal], [{:sent, {:shutdown, :lives}}])
    same(dir, [:exits, :not_shutdown], [{:sent, :shutdown}])
    # (the one that is linked to the killed process is told :killed)
    same(dir, [:kills_linked, :stopped], [{:killed, :killed}], killed)
  end

  @tag :full
  test "it is lost with the link between the nodes", %{dir: dir} do
    same(dir, [:exits_cuts, :stops_after], [{:cut, :shutdown}, {:cut, {:shutdown, :lives}}])

    never = [auto_connect: false]
    assert model([:exits_apart, :stopped], never) == [{:sent, {:shutdown, :lives}}]
    assert model([:exits_apart, :stopped], never ++ @async) == [{:sent, {:shutdown, :lives}}]

    funs = [:exits_apart, :stopped]
    among(real(dir, funs, never), [{:sent, {:shutdown, :lives}}], funs, :before_peers, never)
  end

  test "to a process that is gone: nothing", %{dir: dir} do
    same(dir, [:exits_dead, :dead_pongs], [{:sent, :told}])
  end

  @tag :full
  test "a death does not wait for one that is on its way", %{dir: dir} do
    same(dir, [:exits_late, :passes_on, :hears_death], [
      {:sent, :passed, :there},
      {:sent, :passed, {:later, :boom}}
    ])
  end

  @tag :full
  test "node_steps: :together falls back, with the same ends", %{dir: dir} do
    for {funs, why, outcomes} <- [
          {[:works_exits, :works_until], "GlaNodeStepsOk", [{3, :shutdown}, {3, {:shutdown, 2}}]},
          # (a link between two nodes, from the step that calls link/1 on)
          {[:works_linked, :ends_when_told], "GlaNodeLinksOk",
           [{:shutdown, :shutdown}, {{:shutdown, 3}, :shutdown}]}
        ] do
      name = Enum.join(funs, "_")
      apart = check(name, Fix.LinksBetweenNodes, funs, [])
      together = check("#{name}_together", Fix.LinksBetweenNodes, funs, node_steps: :together)

      if System.get_env("GLA_NODE_STEPS") == nil,
        do: assert(%{why: ^why} = together.stats[:node_steps_first], Check.format(together))

      assert Enum.sort(together.terminals) == Enum.sort(apart.terminals)
      assert ends(apart, 2) == outcomes
      among(real(dir, funs), outcomes, funs, :before_peers, [])
    end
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
