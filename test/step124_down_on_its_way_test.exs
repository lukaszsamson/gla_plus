defmodule GlaPlus.Step124DownOnItsWayTest do
  @moduledoc """
  What another node is told of a death is a signal on its way, also
  without `async_signals`: the `DOWN` message of a monitor, and the exit
  signal of a link, between processes of two nodes. A link that goes
  before it has arrived makes it `noconnection`, and others can run
  before it arrives. (Fixture `test/fixtures/down_on_its_way.ex`; real
  nodes with `GlaPlus.TwoNodes` and `GlaPlus.ThreeNodes`. The programs of
  step 122 are in `test/step122_down_in_transit_test.exs`.)

  What the nodes show has to be one of the model's outcomes; where the
  model has one outcome the nodes have to show it.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ThreeNodes, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @fixture "test/fixtures/down_on_its_way.ex"
  # the reason of the worker that tells its own node first
  @bye {:shutdown, :bye}

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_down_on_way_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])
    :ok = ThreeNodes.compile(dir, [])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp check(name, clients, opts) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "down_on_way_" <> name,
            files: [@fixture],
            clients: clients,
            keep_alive: Keyword.keys(clients),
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

  # what alice returned, in every run (bob returns the same in each)
  defp two(name, left, right, bob, opts \\ []) do
    r =
      check(
        name,
        [
          alice: {Fix.DownOnItsWay, left, [{:pid, :bob}]},
          bob: {Fix.DownOnItsWay, right, [{:pid, :alice}]}
        ],
        [nodes: [left: [:alice], right: [:bob]]] ++ opts
      )

    ends = for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})
    assert Enum.uniq(for {_, b} <- ends, do: b) == [{:ok, bob}]
    Enum.sort(Enum.uniq(for {{:ok, a}, _} <- ends, do: a))
  end

  defp real(dir, left, right, bob) do
    for _ <- 1..@trials do
      {{:ok, a}, {:ok, ^bob}} = TwoNodes.run(dir, Fix.DownOnItsWay, left, right)
      a
    end
  end

  defp among(seen, outcomes),
    do: assert(Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}")

  # ---- the tests whose result differs from the kernel before this step

  @tag :full
  test "the link goes before the DOWN has been sent: the reason, or noconnection", %{dir: dir} do
    outcomes = two("cuts", :told, :cuts, :cut)
    assert outcomes == [down: :noconnection, down: @bye]
    among(real(dir, :told, :cuts, :cut), outcomes)
  end

  @tag :full
  test "bob tells alice of the death before the DOWN arrives", %{dir: dir} do
    outcomes = two("told", :told, :tells, :told)
    assert outcomes == [down: @bye, over: @bye]
    among(real(dir, :told, :tells, :told), outcomes)
  end

  @tag :full
  test "three nodes: alice hears of the death through b before the DOWN arrives", %{dir: dir} do
    r =
      check(
        "three",
        [
          alice: {Fix.DownOnItsWay, :a_told, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.DownOnItsWay, :b_passes, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.DownOnItsWay, :c_tells, [{:pid, :alice}, {:pid, :bob}]}
        ],
        nodes: [a: [:alice], b: [:bob], c: [:carol]]
      )

    outcomes =
      Enum.sort(Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob, t.carol})))

    assert outcomes == [
             {{:ok, {:down, @bye}}, {:ok, :passed}, {:ok, :told}},
             {{:ok, {:over, @bye}}, {:ok, :passed}, {:ok, :told}}
           ]

    seen =
      for _ <- 1..@trials,
          do: ThreeNodes.run(dir, Fix.DownOnItsWay, [:a_told, :b_passes, :c_tells])

    among(seen, outcomes)
  end

  # (the second death does not wait until the first one's DOWN is in)
  @tag :full
  test "two deaths, and the link goes: each is normal or noconnection", %{dir: dir} do
    outcomes = two("two", :watches_two, :two_end, :cut)

    assert outcomes == [
             {:noconnection, :noconnection},
             {:noconnection, :normal},
             {:normal, :noconnection},
             {:normal, :normal}
           ]

    among(real(dir, :watches_two, :two_end, :cut), outcomes)
  end

  @tag :full
  test "the node stops behind the death: the reason, or noconnection", %{dir: dir} do
    r =
      check(
        "stops",
        [
          alice: {Fix.DownOnItsWay, :stops, [{:pid, :bob}]},
          bob: {Fix.DownOnItsWay, :tells, [{:pid, :alice}]}
        ],
        nodes: [left: [:alice], right: [:bob]]
      )

    outcomes = Enum.sort(Enum.uniq(for t <- r.terminals, do: t.alice))
    assert outcomes == [{:ok, :noconnection}, {:ok, @bye}]

    seen = for _ <- 1..@trials, do: TwoNodes.run(dir, Fix.DownOnItsWay, :stops, :tells)
    among(for({a, _} <- seen, do: a), outcomes)
  end

  @tag :full
  test "the exit signal of a link is on its way too", %{dir: dir} do
    outcomes = two("link_cuts", :told_link, :cuts, :cut)
    assert outcomes == [exit: :noconnection, exit: @bye]
    among(real(dir, :told_link, :cuts, :cut), outcomes)

    outcomes = two("link_told", :told_link, :tells, :told)
    assert outcomes == [exit: @bye, over: @bye]
    among(real(dir, :told_link, :tells, :told), outcomes)
  end

  # normal does nothing to a process that does not trap exits,
  # noconnection ends it
  @tag :full
  test "a linked process that does not trap exits, and the worker ends with normal",
       %{dir: dir} do
    outcomes =
      two("helper_cuts", :helper_links, :cuts_tells, :cut, expect_exit: [spawned2: :noconnection])

    assert outcomes == [:lives, :noconnection]
    among(real(dir, :helper_links, :cuts_tells, :cut), outcomes)

    assert two("helper_stays", :helper_links, :normal_tells, :told) == [:lives]
    assert Enum.uniq(real(dir, :helper_links, :normal_tells, :told)) == [:lives]
  end

  @tag :full
  test "the link is taken away while its exit signal is on its way", %{dir: dir} do
    outcomes = two("unlinks", :unlinks, :tells_pongs, :told)
    assert outcomes == [{:none, :none}, {@bye, :none}]
    among(real(dir, :unlinks, :tells_pongs, :told), outcomes)
  end

  # ---- the steps of a node taken together

  @tag :full
  test "node_steps: :together, a DOWN on its way while both nodes use tables: the same ends" do
    run = fn tag, opts ->
      check(
        "works_" <> tag,
        [
          alice: {Fix.DownOnItsWay, :works, [{:pid, :bob}]},
          bob: {Fix.DownOnItsWay, :works_cuts, [{:pid, :alice}]}
        ],
        [nodes: [left: [:alice], right: [:bob]]] ++ opts
      )
    end

    apart = run.("apart", [])
    together = run.("together", node_steps: :together)

    if System.get_env("GLA_NODE_STEPS") == nil do
      assert together.stats[:node_steps_first] == nil, Check.format(together)
      assert together.stats.distinct < apart.stats.distinct
    end

    assert {together.kind, together.property} == {apart.kind, apart.property}
    assert Enum.sort(together.terminals) == Enum.sort(apart.terminals)

    assert Enum.sort(Enum.uniq(for t <- together.terminals, do: t.alice)) ==
             for(
               {early, why} <- [
                 {:noconnection, :noconnection},
                 {:none, :noconnection},
                 {:none, :normal},
                 {:normal, :normal}
               ],
               do: {:ok, {3, early, why}}
             )
  end

  # (an exit signal between nodes can end a process: such a scenario is
  # checked with the steps apart, for the link it has)
  @tag :full
  test "node_steps: :together, a link between nodes: checked again with the steps apart" do
    ends =
      two("link_together", :helper_links, :cuts_tells, :cut,
        node_steps: :together,
        expect_exit: [spawned2: :noconnection]
      )

    assert ends == [:lives, :noconnection]

    r =
      check(
        "link_falls_back",
        [
          alice: {Fix.DownOnItsWay, :told_link, [{:pid, :bob}]},
          bob: {Fix.DownOnItsWay, :tells, [{:pid, :alice}]}
        ],
        nodes: [left: [:alice], right: [:bob]],
        node_steps: :together
      )

    if System.get_env("GLA_NODE_STEPS") != "0",
      do: assert(r.stats[:node_steps_first] != nil)
  end

  # ---- one outcome, as before

  @tag :full
  test "linked again while the exit signal is on its way: the first EXIT has the reason",
       %{dir: dir} do
    assert two("links_again", :links_again, :tells, :told) == [@bye]
    assert Enum.uniq(real(dir, :links_again, :tells, :told)) == [@bye]
  end

  test "the monitor is taken away while its DOWN is on its way: no DOWN", %{dir: dir} do
    assert two("unwatches", :unwatches, :tells_pongs, :told) == [:none]
    assert Enum.uniq(real(dir, :unwatches, :tells_pongs, :told)) == [:none]
  end

  # What the worker sent before it ended is ahead of the DOWN, and the
  # link that goes can take both along, as the nodes show, the message
  # being large. (Until step 126 that was a run with async_signals only.)
  @tag :full
  test "the last message of the process that ends is ahead of the DOWN", %{dir: dir} do
    outcomes = two("last", :last_word, :last_cuts, :cut)
    assert outcomes == [last: :noconnection, last: :normal, none: :noconnection]
    assert two("last_async", :last_word, :last_cuts, :cut, async_signals: true) == outcomes
    among(real(dir, :last_word, :last_cuts, :cut), outcomes)
  end
end
