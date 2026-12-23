defmodule GlaPlus.Step107DistributedLawsTest do
  @moduledoc """
  The laws for programs on several nodes that `GlaPlus.Laws` gives, each
  on a small program that keeps it and on one that breaks it
  (test/fixtures/dist_laws.ex), so that every law is seen to fail:

    * a property function that is given arguments (`{Mod, :fun, args}`),
      which is what the laws are;
    * `converges/3` and `ends_linked/1`: a set kept on two nodes;
    * `at_most_one/3` and `exactly_one/3`: a leader on each node;
    * the checks `:no_stale_incarnation` and `:no_dead_pids_in_tables`:
      a directory of pids, in a state and in a table;
    * `live_owner_kept/4` and `owners/3`: a registry of names on each
      node;
    * `partition_heals/3`: the set and the leaders with a link that goes
      and comes back.

  The same laws on code that is not written for them: steps 89, 94, 98
  and 101.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @fix Fix.DistLaws
  @law "GlaPlus.Laws.Distributed."

  defp run(name, scenario) do
    Check.run(
      Map.merge(%{name: "dist_laws_#{name}", files: ["test/fixtures/dist_laws.ex"]}, scenario)
    )
  end

  defp passes(r), do: assert(r.kind == :pass and r.exhaustive, Check.format(r))

  defp fails(r, property) do
    assert {r.kind, r.property} == {:counterexample, property}, Check.format(r)
    r
  end

  ## a set on two nodes

  defp replicas(mode, more) do
    Map.merge(
      %{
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

  defp same_items(opts \\ []), do: Laws.converges({@fix, :items}, [left: :ra, right: :rb], opts)

  describe "a property function that is given arguments" do
    @tag :full
    test "finally: and observe:" do
      r =
        run(
          "args",
          replicas(:union,
            finally: [{@fix, :answered, [:ca, :ok]}, {@fix, :answered, [:cb, :ok]}],
            observe: {@fix, :both, [:ca, :cb]}
          )
        )

      passes(r)
      assert r.terminals == [{{:ok, :ok}, {:ok, :ok}}]
    end

    @tag :full
    test "a counterexample names the function with its arity and says what it was given" do
      r = run("args_false", replicas(:union, finally: [{@fix, :answered, [:ca, :no]}]))
      r = fails(r, "Fix.DistLaws.answered/3")
      assert r.reason =~ "[:ca, :no]"
    end

    @tag :full
    test "invariants:, with the pid of a process" do
      r = run("args_always", replicas(:union, invariants: [{@fix, :known, [:ra, {:pid, :ra}]}]))
      passes(r)
    end

    test "what is no function with a list of arguments is refused" do
      for key <- [:finally, :invariants] do
        assert_raise ArgumentError, ~r/#{key}: takes/, fn ->
          GlaPlus.Scenario.new(%{name: "bad", clients: [], "#{key}": [{@fix, :answered, :ca}]})
        end
      end

      assert_raise ArgumentError, ~r/terms without functions/, fn ->
        law = {@fix, :answered, [:ca, fn -> :ok end]}
        GlaPlus.Scenario.new(%{name: "bad", clients: [], finally: [law]})
      end

      assert_raise ArgumentError, ~r/as \{Module, :function\}/, fn ->
        apply(Laws, :converges, [fn view, name -> view.state[name] end, [left: :ra, right: :rb]])
      end

      assert_raise ArgumentError, ~r/\[node: instance, ...\]/, fn ->
        apply(Laws, :converges, [:state, [:ra, :rb]])
      end

      assert_raise ArgumentError, ~r/when:/, fn ->
        apply(Laws, :at_most_one, [{@fix, :leader?}, [left: :la], [when: :connected]])
      end

      assert_raise ArgumentError, ~r/observe:/, fn ->
        GlaPlus.Scenario.new(%{name: "bad", clients: [], observe: {@fix, :both, :ca}})
      end
    end
  end

  describe "converges" do
    test "additions that are sent to the other node: both have both" do
      r =
        run(
          "union",
          replicas(:union, finally: [Laws.ends_linked([:left, :right]), same_items()])
        )

      passes(r)
    end

    test "what arrives replaces what is there: they differ" do
      r = run("last", replicas(:last, finally: [same_items()]))
      r = fails(r, @law <> "converges/4")
      assert r.reason =~ "Fix.DistLaws"
    end

    @tag :full
    test "observed by the clients' results, and by the states with the peer's pid in them" do
      r =
        run(
          "results",
          replicas(:union, finally: [Laws.converges(:result, left: :ca, right: :cb)])
        )

      passes(r)

      r =
        run("states", replicas(:union, finally: [Laws.converges(:state, left: :ra, right: :rb)]))

      fails(r, @law <> "converges/4")
    end

    # The link goes and stays away (auto_connect: false), and an addition
    # made after that is lost.
    defp parted(finally) do
      replicas(:union,
        clients: [ca: {@fix, :part, [{:pid, :rb}]}, cb: {@fix, :add, [{:pid, :rb}, 2]}],
        auto_connect: false,
        finally: finally
      )
    end

    @tag :full
    test "a run that ends apart: no word of :linked, a counterexample of :always" do
      passes(run("parted", parted([same_items()])))
      fails(run("parted_always", parted([same_items(when: :always)])), @law <> "converges/4")
    end

    @tag :full
    test "... and ends_linked says that it ended apart" do
      r = run("parted_linked", parted([Laws.ends_linked([:left, :right]), same_items()]))
      fails(r, @law <> "ends_linked/2")
    end
  end

  ## a leader on each node

  defp leaders(mode, more) do
    Map.merge(
      %{
        nodes: [left: [:la], right: [:lb]],
        servers: [la: {Fix.DistLaws.Leader, mode}, lb: {Fix.DistLaws.Leader, mode}]
      },
      Map.new(more)
    )
  end

  defp one_leader(opts \\ []),
    do: Laws.at_most_one({@fix, :leader?}, [left: :la, right: :lb], opts)

  defp a_leader(opts \\ []), do: Laws.exactly_one({@fix, :leader?}, [left: :la, right: :lb], opts)

  describe "at_most_one" do
    test "the node with the least name leads: never two, and one at the end" do
      r = run("least", leaders(:least, invariants: [one_leader()], finally: [a_leader()]))
      passes(r)
    end

    @tag :full
    test "both lead: found in a state, and at the end" do
      r = run("stubborn", leaders(:stubborn, invariants: [one_leader()]))
      fails(r, @law <> "at_most_one/4")

      r = run("stubborn_end", leaders(:stubborn, finally: [a_leader()]))
      fails(r, @law <> "exactly_one/4")
    end

    # the link goes and stays away
    defp apart(invariants) do
      leaders(:least,
        nodes: [left: [:la, :cc], right: [:lb]],
        clients: [cc: {@fix, :part, [{:pid, :lb}]}],
        auto_connect: false,
        invariants: invariants
      )
    end

    @tag :full
    test "apart, each leads: two in every state, none in the states that are linked" do
      fails(run("apart_always", apart([one_leader(when: :always)])), @law <> "at_most_one/4")
      passes(run("apart", apart([one_leader()])))
    end
  end

  ## a directory of pids

  defp directory(where, mode, checks) do
    %{
      nodes: [left: [:dir, :alice], right: [:bob]],
      servers: [dir: {Fix.DistLaws.Dir, {where, mode}}],
      clients: [alice: {@fix, :stops, [{:pid, :dir}, {:pid, :bob}]}, bob: {@fix, :idle, []}],
      checks: checks
    }
  end

  @all [:no_stale_incarnation, :no_dead_pids_in_state, :no_dead_pids_in_tables]

  describe "no_stale_incarnation" do
    for where <- [:state, :table] do
      @tag :full
      test "the pid of a process of a node that stopped, monitored, in a #{where}: taken out" do
        passes(run("dir_#{unquote(where)}", directory(unquote(where), :monitoring, @all)))
      end

      if where not in [:state], do: @tag(:full)

      test "... not monitored, in a #{where}: found" do
        r =
          run(
            "dir_#{unquote(where)}_kept",
            directory(unquote(where), :forgetful, [:no_stale_incarnation])
          )

        fails(r, "no_stale_incarnation")
      end
    end

    @tag :full
    test "a row of a table: not seen by no_dead_pids_in_state, found by no_dead_pids_in_tables" do
      r = run("dir_table_state", directory(:table, :forgetful, [:no_dead_pids_in_state]))
      passes(r)
      r = run("dir_table_rows", directory(:table, :forgetful, [:no_dead_pids_in_tables]))
      fails(r, "no_dead_pids_in_tables")
    end

    # (one node, a process that ended by itself)
    @tag :full
    test "a process that ended and whose node did not stop is no stale incarnation" do
      ended = fn checks ->
        %{
          servers: [dir: {Fix.DistLaws.Dir, {:table, :forgetful}}],
          clients: [alice: {@fix, :ends, [{:pid, :dir}]}],
          checks: checks
        }
      end

      passes(run("dir_ended", ended.([:no_stale_incarnation])))
      fails(run("dir_ended_rows", ended.([:no_dead_pids_in_tables])), "no_dead_pids_in_tables")
    end
  end

  ## a registry of names

  defp names(mode, more) do
    Map.merge(
      %{
        nodes: [left: [:na, :ca], right: [:nb, :cb]],
        servers: [
          na: {Fix.DistLaws.Names, {mode, {:pid, :nb}}},
          nb: {Fix.DistLaws.Names, {mode, {:pid, :na}}}
        ],
        clients: [
          ca: {@fix, :register, [{:pid, :na}, :key]},
          cb: {@fix, :unregister, [{:pid, :nb}, :key]}
        ],
        keep_alive: [:ca, :cb],
        finally: [
          Laws.live_owner_kept({@fix, :registered}, {@fix, :owner}, left: :na, right: :nb)
        ]
      },
      Map.new(more)
    )
  end

  describe "live_owner_kept" do
    test "a name is given back only by the process that has it: the owner keeps it" do
      passes(run("names", names(:careful, [])))
    end

    test "a name is given back by anybody: a live owner loses it" do
      fails(run("names_careless", names(:careless, [])), @law <> "live_owner_kept/5")
    end

    @tag :full
    test "... and owners/3 says who has it at the end of each run" do
      r =
        run(
          "names_owners",
          names(:careless,
            finally: [],
            observe: Laws.owners({@fix, :registered}, {@fix, :owner}, left: :na, right: :nb)
          )
        )

      passes(r)
      ends = for [{:key, [_owner], holders}] <- r.terminals, do: Keyword.keys(holders)
      assert length(r.terminals) > 1 and length(ends) == length(r.terminals)
      assert Enum.all?(ends, &(&1 == [:na, :nb]))
      # (in some run both have the owner, in some run neither has anybody)
      assert Enum.any?(r.terminals, &match?([{:key, [pid], [na: pid, nb: pid]}], &1))
      assert Enum.any?(r.terminals, &match?([{:key, [_], [na: nil, nb: nil]}], &1))
    end

    @tag :full
    test "an owner that has ended is no owner (a client that is not kept alive)" do
      passes(run("names_ended", names(:careless, keep_alive: [])))
    end
  end

  ## a link that goes and comes back

  describe "partition_heals" do
    test "the scenario has a process more, on the node that cuts" do
      s = Laws.partition_heals(replicas(:union, []), {:left, :right}, name: :cutter, pause: 5)
      assert s.nodes == [left: [:ra, :ca, :cutter], right: [:rb, :cb]]
      assert s.clients[:cutter] == {GlaPlus.Laws.Distributed, :cut_and_heal, [[:right], 5]}
      assert GlaPlus.Laws.Distributed in s.modules

      three = %{nodes: [a: [:la], b: [:lb], c: [:lc]], clients: []}
      s = Laws.partition_heals(three, {:a, [:b, :c]})
      assert s.nodes == [a: [:la, :netsplit], b: [:lb], c: [:lc]]
      assert s.clients == [netsplit: {GlaPlus.Laws.Distributed, :cut_and_heal, [[:b, :c], 0]}]

      for cut <- [{:left, :left}, {:left, :nowhere}, {:left, []}] do
        assert_raise ArgumentError, fn -> Laws.partition_heals(replicas(:union, []), cut) end
      end

      assert_raise ArgumentError, fn ->
        Laws.partition_heals(replicas(:union, []), {:left, :right}, name: :ca)
      end
    end

    @tag :full
    test "an addition on its way when the link goes is lost: the sets differ after the heal" do
      r =
        replicas(:union, finally: [Laws.ends_linked([:left, :right]), same_items()])
        |> Laws.partition_heals({:left, :right})
        |> then(&run("heals_union", &1))

      fails(r, @law <> "converges/4")
    end

    # (one addition: with one on each side it is 49 390 states and more,
    # and a mailbox of 4 is too small for the sets that cross)
    @tag :full
    test "... and with the whole set sent when the peer is back they agree" do
      r =
        replicas(:repair,
          nodes: [left: [:ra, :ca], right: [:rb]],
          clients: [ca: {@fix, :add, [{:pid, :ra}, 1]}],
          bounds: %{max_mailbox: 8},
          finally: [Laws.ends_linked([:left, :right]), same_items()],
          # (step 116: the runs did have the partition, and it healed)
          cover: [partition: Laws.covers_partition(:left, :right)],
          cover_finally: [healed: {@fix, :cut_and_healed}]
        )
        |> Laws.partition_heals({:left, :right})
        |> then(&run("heals_repair", &1))

      passes(r)
      assert Enum.map(r.cover, &{&1.name, &1.status}) == [partition: :reached, healed: :reached]
    end

    # (step 116) The law of the test above the last, without the process
    # that cuts: the sets agree, because no link went. cover: says so.
    @tag :full
    test "without the cut the union passes, and cover: says that no partition happened" do
      scenario = replicas(:union, finally: [Laws.ends_linked([:left, :right]), same_items()])
      passes(run("no_cut", scenario))

      r = run("no_cut_cover", Map.put(scenario, :cover, [Laws.covers_partition(:left, :right)]))
      assert r.kind == :not_covered, Check.format(r)
      assert r.reason =~ "GlaPlus.Laws.Distributed.covers_partition(:left, :right)"

      assert [%{status: :not_reached}] = r.cover
    end

    @tag :full
    test "leaders: two while apart, two in a state that is linked again, one at the end" do
      healed = fn name, more ->
        leaders(:least, more) |> Laws.partition_heals({:left, :right}) |> then(&run(name, &1))
      end

      fails(
        healed.("heals_two", invariants: [one_leader(when: :always)]),
        @law <> "at_most_one/4"
      )

      # (the link is back before the follower has been told)
      fails(healed.("heals_linked", invariants: [one_leader()]), @law <> "at_most_one/4")
      passes(healed.("heals_one", finally: [Laws.ends_linked([:left, :right]), a_leader()]))
    end

    # (a and b each see c and not the other, and each has the least name it
    # sees. Cut off from b and c both, `{:a, [:b, :c]}`, it is the same law
    # and 245 957 states.)
    @tag :full
    test "three nodes, a link between two of them: two leaders while it is gone, one at the end" do
      three = fn name, more ->
        %{
          nodes: [a: [:la], b: [:lb], c: [:lc]],
          servers: for(n <- [:la, :lb, :lc], do: {n, {Fix.DistLaws.Leader, :least}})
        }
        |> Map.merge(Map.new(more))
        |> Laws.partition_heals({:a, :b})
        |> then(&run(name, &1))
      end

      all = [a: :la, b: :lb, c: :lc]

      r =
        three.("three_heals",
          finally: [
            Laws.ends_linked([:a, :b, :c]),
            Laws.exactly_one({@fix, :leader?}, all)
          ]
        )

      passes(r)

      r =
        three.("three_two", invariants: [Laws.at_most_one({@fix, :leader?}, all, when: :always)])

      fails(r, @law <> "at_most_one/4")
    end
  end
end
