defmodule GlaPlus.Step155GlobalRacesTest do
  @moduledoc """
  `:global` between the end of a connection and the exchange of names
  over the next one, in the model and on real nodes
  (test/fixtures/global_races.ex). What the nodes show has to be one of
  the model's ends.

    * A registration does not wait for the exchange of names that a new
      connection starts (the name servers wait 200 ms and more before
      they lock). Both sides of a cut can so have a name, and the
      exchange then ends the process of one of them.
    * The name server of each node handles the end of a connection at
      its own moment: its nodedown, the report of the lost connection it
      gets from another node, the request to disconnect. A registration
      can come between any two of them.
    * A node that is asked to disconnect closes the connection. What its
      processes got and what was sent to it before the request is not
      lost.
    * Two nodes that are connected again when the reports of the cut are
      handled can each remove the other and ignore the other's request:
      the connection stays, no names are exchanged, `sync/0` waits.
    * What the model does not have stops the check.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ThreeNodes, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @file_name "test/fixtures/global_races.ex"
  @mod Fix.GlobalRaces

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_global_races_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@file_name])
    :ok = ThreeNodes.compile(dir, [])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp two(name, fa, fb, opts) do
    Check.run(
      Map.merge(
        %{
          name: "global_races_" <> name,
          files: [@file_name],
          nodes: [left: [:alice], right: [:bob]],
          clients: [alice: {@mod, fa, [{:pid, :bob}]}, bob: {@mod, fb, [{:pid, :alice}]}],
          keep_alive: [:alice, :bob],
          checks: [:one_outcome],
          bounds: %{max_spawns: 1}
        },
        Map.new(opts)
      )
    )
  end

  defp three(name, [fa, fb, fc], opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "global_races_" <> name,
          files: [@file_name],
          nodes: [a: [:alice], b: [:bob], c: [:carol]],
          clients: [
            alice: {@mod, fa, [{:pid, :bob}, {:pid, :carol}]},
            bob: {@mod, fb, [{:pid, :alice}, {:pid, :carol}]},
            carol: {@mod, fc, [{:pid, :alice}, {:pid, :bob}]}
          ],
          connect_all: true,
          keep_alive: [:alice, :bob, :carol],
          checks: [:one_outcome],
          bounds: %{max_spawns: 1}
        },
        Map.new(opts)
      )
    )
  end

  defp ends(r), do: r.terminals |> Enum.map(&TwoNodes.norm/1) |> Enum.uniq() |> Enum.sort()

  describe "a registration and the exchange of names over a new connection" do
    # The exchange was done before any registration: `{:yes, :no}` only.
    @tag :full
    test "both sides of a cut can have the name", %{dir: dir} do
      r = two("both", :first2, :second2, expect_exit: [spawned1: :killed])

      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

      assert ends(r) == [
               %{alice: {:ok, :yes}, bob: {:ok, :no}},
               %{alice: {:ok, :yes}, bob: {:ok, :yes}}
             ]

      together =
        two("both_together", :first2, :second2,
          expect_exit: [spawned1: :killed],
          node_steps: :together
        )

      assert together.stats.node_steps_first.why == "GlaNodeStepsOk", Check.format(together)
      assert together.property == r.property
      assert ends(together) == ends(r)

      for _ <- 1..5 do
        assert TwoNodes.run(dir, @mod, :first2, :second2) == {{:ok, :yes}, {:ok, :yes}}
      end
    end

    # The second node registers its own process. The resolver of the
    # name (`:global.random_exit_name/3`) kills the process of the larger
    # node, here the second, which is in `sync/0`: the first node hears
    # of it from a process that watches. The model had two ends, both
    # with `:done`.
    @tag :full
    test "the exchange then ends the process of the larger node", %{dir: dir} do
      r = two("killed", :waits2, :answers2, expect_exit: [bob: :killed])

      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

      assert ends(r) == [
               %{alice: {:ok, {:yes, :done}}, bob: {:ok, :no}},
               %{alice: {:ok, {:yes, :killed}}, bob: {:exit, :killed}},
               %{alice: {:ok, {:yes, :noproc}}, bob: {:exit, :killed}}
             ]

      for _ <- 1..3 do
        assert {:not_finished, {{:ok, first}, :none}} =
                 TwoNodes.run(dir, @mod, :waits2, :answers2)

        assert first in for(e <- ends(r), e.bob == {:exit, :killed}, do: elem(e.alice, 1))
      end
    end

    # On three nodes that share their names the reports of the cut end
    # the other connections too, at any moment of the registrations. The
    # exhaustive check of this did not end in 25 minutes (one run does
    # not finish: the second node disconnects for a request that was
    # sent before the message to it). A random search finds the run in
    # which both have the name, which is what three nodes show.
    test "the same on three nodes with a shared mesh", %{dir: dir} do
      funs = [:first, :second, :idle]

      r =
        three("both3", funs,
          checks: [],
          expect_exit: [spawned1: :killed],
          finally: [{@mod, :not_both}],
          search: {:random, runs: 20_000, depth: 200, seed: 7}
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GlobalRaces.not_both/1"

      for _ <- 1..3 do
        assert ThreeNodes.run(dir, @mod, funs, connect_all: true) ==
                 {{:ok, :yes}, {:ok, :yes}, {:ok, :ok}}
      end
    end
  end

  describe "a disconnect that a name server asks for" do
    # a - b is cut, and the reports make a disconnect from c. What a sent
    # to c before is in the connection ahead of all that. The cut of the
    # model dropped it: a deadlock that no node shows.
    @tag :full
    test "does not lose what the node that disconnects had sent", %{dir: dir} do
      funs = [:tells_third, :idle, :told]
      r = three("told", funs)

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert ends(r) == [%{alice: {:ok, :sent}, bob: {:ok, :ok}, carol: {:ok, :got}}]

      for _ <- 1..5 do
        assert ThreeNodes.run(dir, @mod, funs, connect_all: true) ==
                 {{:ok, :sent}, {:ok, :ok}, {:ok, :got}}
      end
    end
  end

  describe "slow name servers on real nodes" do
    # (The name servers are suspended for some hundred milliseconds. A
    # run in which the nodes get too little time does not finish and is
    # not counted.)
    defp held(dir, funs) do
      for _ <- 1..5,
          {{:ok, first}, {:ok, :ok}, {:ok, :ok}} <-
            [ThreeNodes.run(dir, @mod, funs, connect_all: true)],
          do: first
    end

    # Each of the two removes the other and ignores the other's request
    # to disconnect: they stay connected, and sync/0 does not return.
    # The model has this as a process that waits in sync/0 for ever
    # (test/step96_three_nodes_test.exs, "the rejoining node can
    # wait in sync forever").
    @tag :full
    test "two nodes can stay connected without exchanging names", %{dir: dir} do
      seen = held(dir, [:held_rejoin, :holds_later, :holds_reports])
      assert {:sync_waits, [:b]} in seen
      assert Enum.uniq(seen) -- [{:ok, []}, {:sync_waits, [:b]}] == []
    end
  end

  describe "what is not modelled stops the check" do
    test "a node stop with shared names" do
      r = three("stop", [:stopper, :idle, :idle])
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "a node stop with connect_all: true is not modelled"
    end

    @tag :full
    test "Node.list(:known)" do
      r = three("known", [:known, :idle, :idle])
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "nodes(:known) includes remembered nodes"
    end

    # `node_type:` is the one option of monitor_nodes/2 the model has
    @tag :full
    test "an option of monitor_nodes/2 other than node_type" do
      r = three("reasons", [:reasons, :idle, :idle])
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "options other than node_type"

      r = three("hidden", [:hidden, :idle, :idle])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    @tag :full
    test "a disconnect while a resolver of the program runs" do
      r = two("resolver", :left, :right, bounds: %{max_spawns: 2})
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "a disconnect while a resolver of a global name conflict runs"
    end
  end
end
