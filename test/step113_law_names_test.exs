defmodule GlaPlus.Step113LawNamesTest do
  @moduledoc """
  Step 113: a law of `GlaPlus.Laws` cannot pass by a typo.

    * Every node a law is given is a node of the scenario, and every
      instance that is a process (always with `:state` and `:result`, and
      an atom given to a function) is a process of the scenario on the
      node it is listed under: `GlaPlus.Scenario.new/1` raises otherwise.
      Before, `converges(..., left: :ra, rigth: :rb)` passed: the node
      `:rigth` has no link, so the law took the nodes for parted and said
      nothing.
    * A predicate of `at_most_one/3` or `exactly_one/3` that returns
      something else than `true` or `false` stops the check with the
      property function's error (`:unsupported`); before, it counted as
      false, and two leaders passed.
    * An instance that is not a name (`{:replica, :ra}`) reaches the
      function as the law was given it.
    * A stub keyed by a function that does not exist (it would replace
      nothing) is refused by `GlaPlus.Check.run/1`.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Scenario}

  @moduletag :capture_log
  @moduletag timeout: 600_000

  @fix Fix.DistLaws
  @law "GlaPlus.Laws.Distributed."

  defp replicas(mode, more) do
    Map.merge(
      %{
        name: "law_names_#{mode}",
        files: ["test/fixtures/dist_laws.ex"],
        nodes: [left: [:ra, :ca], right: [:rb, :cb]],
        servers: [
          ra: {Fix.DistLaws.Replica, {mode, {:pid, :rb}}},
          rb: {Fix.DistLaws.Replica, {mode, {:pid, :ra}}}
        ],
        clients: [ca: {@fix, :add, [{:pid, :ra}, 1]}, cb: {@fix, :add, [{:pid, :rb}, 2]}]
      },
      Map.new(more)
    )
  end

  defp refused(law_key, law, pattern) do
    entry = if law_key == :observe, do: law, else: [law]
    e = assert_raise ArgumentError, fn -> Scenario.new(replicas(:last, [{law_key, entry}])) end
    assert e.message =~ "GlaPlus.Laws.", e.message
    assert e.message =~ pattern, e.message
    e.message
  end

  describe "names a law is given are the scenario's" do
    test "a node that is not one: named, with the nodes there are" do
      law = Laws.converges({@fix, :items}, left: :ra, rigth: :rb)
      msg = refused(:finally, law, ":rigth is not a node of the scenario")
      assert msg =~ "[:left, :right]"

      msg = refused(:finally, Laws.ends_linked([:left, :rigth]), ":rigth is not a node")
      assert msg =~ "GlaPlus.Laws.ends_linked"
    end

    test "every constructor that takes instances" do
      bad = [left: :ra, right: :rbb]

      for law <- [
            Laws.converges({@fix, :items}, bad),
            Laws.converges(:state, bad),
            Laws.converges(:result, bad),
            Laws.at_most_one({@fix, :leader?}, bad),
            Laws.exactly_one({@fix, :leader?}, bad),
            Laws.live_owner_kept({@fix, :registered}, {@fix, :owner}, bad),
            Laws.holders_alive({@fix, :registered}, bad)
          ] do
        msg = refused(:finally, law, "the instance :rbb is not a process")
        # (the names there are)
        assert msg =~ ":ra" and msg =~ ":rb", msg
      end

      for law <- [Laws.at_most_one({@fix, :leader?}, bad, when: :always)] do
        refused(:invariants, law, ":rbb")
      end

      refused(:observe, Laws.owners({@fix, :registered}, {@fix, :owner}, bad), ":rbb")
    end

    test "a process listed under a node it is not on" do
      law = Laws.converges({@fix, :items}, left: :rb, right: :ra)
      refused(:finally, law, ":rb is on the node :right, not :left")
    end

    test ":state is about the processes that have one" do
      msg = refused(:finally, Laws.converges(:state, left: :ca, right: :cb), "with a state")
      assert msg =~ "[:ra, :rb]"
      # :result: every process
      assert %Scenario{} =
               Scenario.new(
                 replicas(:last, finally: [Laws.converges(:result, left: :ca, right: :cb)])
               )
    end

    test "an instance that is not a name is the function's, and kept as it is" do
      law = Laws.converges({@fix, :items_of}, left: {:replica, :ra}, right: {:replica, :rb})
      s = Scenario.new(replicas(:last, finally: [law]))

      assert [{:finally, GlaPlus.Laws.Distributed, :converges, [_, instances, :linked]}] =
               Scenario.elixir_props(s)

      assert instances == [left: {:replica, :ra}, right: {:replica, :rb}]
    end

    test "a scenario without nodes: the node is nil" do
      one = %{
        name: "law_names_one",
        servers: [ra: {Fix.DistLaws.Replica, {:last, nil}}],
        clients: [ca: {@fix, :add, [{:pid, :ra}, 1]}]
      }

      assert %Scenario{} =
               Scenario.new(Map.put(one, :finally, [Laws.converges(:state, nil: :ra)]))

      e =
        assert_raise ArgumentError, fn ->
          Scenario.new(Map.put(one, :finally, [Laws.converges(:state, left: :ra)]))
        end

      assert e.message =~ "write nil"

      e =
        assert_raise ArgumentError, fn ->
          Scenario.new(Map.put(one, :finally, [Laws.ends_linked([:left, :right])]))
        end

      assert e.message =~ "has no nodes"
    end

    test "a law written as the tuple, without GlaPlus.Laws, is checked too" do
      law = {GlaPlus.Laws.Distributed, :converges, [:state, [left: :ra, rigth: :rb], :linked]}
      refused(:finally, law, ":rigth")
    end
  end

  describe "other keys that name a function" do
    test "a stub of a function that is not there is refused before the translation" do
      e =
        assert_raise ArgumentError, fn ->
          Check.run(replicas(:last, stubs: %{{@fix, :ad, 2} => {@fix, :add}}))
        end

      assert e.message =~ "Fix.DistLaws.ad/2 is not a function of Fix.DistLaws"

      e =
        assert_raise ArgumentError, fn ->
          Check.run(replicas(:last, stubs: %{{@fix, :add, 3} => {@fix, :add}}))
        end

      assert e.message =~ "Fix.DistLaws.add has the arities [2]"
    end
  end

  describe "in the model" do
    @describetag :tlc

    # the review's scenario: :last loses an addition, so the two differ
    test "the typo is refused; spelt right, the law finds the counterexample" do
      typo = Laws.converges({@fix, :items}, [{:left, :ra}, {:rigth, :rb}])

      assert_raise ArgumentError, ~r/:rigth is not a node/, fn ->
        Check.run(replicas(:last, finally: [Laws.ends_linked([:left, :right]), typo]))
      end

      right = Laws.converges({@fix, :items}, [{:left, :ra}, {:right, :rb}])
      r = Check.run(replicas(:last, finally: [Laws.ends_linked([:left, :right]), right]))
      assert {r.kind, r.property} == {:counterexample, @law <> "converges/4"}, Check.format(r)
    end

    test "an instance that is not a name reaches the function" do
      law = Laws.converges({@fix, :items_of}, left: {:replica, :ra}, right: {:replica, :rb})

      r = Check.run(replicas(:union, name: "law_names_tuple_union", finally: [law]))
      assert r.kind == :pass and r.exhaustive, Check.format(r)

      r = Check.run(replicas(:last, name: "law_names_tuple_last", finally: [law]))
      assert {r.kind, r.property} == {:counterexample, @law <> "converges/4"}, Check.format(r)
    end

    @tag :full
    test "a predicate that returns no boolean stops the check, it does not count as false" do
      leaders = %{
        name: "law_names_role",
        files: ["test/fixtures/dist_laws.ex"],
        nodes: [left: [:la], right: [:lb]],
        servers: [la: {Fix.DistLaws.Leader, :stubborn}, lb: {Fix.DistLaws.Leader, :stubborn}]
      }

      # (both lead: with leader?/2 it is a counterexample, step 107; with
      # role/2, which returns :leader, it passed before step 113)
      for {key, law} <- [
            invariants: Laws.at_most_one({@fix, :role}, left: :la, right: :lb),
            finally: Laws.exactly_one({@fix, :role}, left: :la, right: :lb)
          ] do
        r = Check.run(Map.put(leaders, key, [law]))
        assert r.kind == :unsupported, Check.format(r)
        assert r.reason =~ "raised" and r.reason =~ "not_a_boolean", r.reason
        assert r.reason =~ "{Fix.DistLaws, :role}"
      end
    end
  end
end
