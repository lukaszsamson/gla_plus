Code.require_file("fixtures/membership221.ex", __DIR__)

defmodule GlaPlus.Step221MembershipLawTest do
  # Laws.membership_consistent/4: the snapshot a watcher got, with what it was
  # told after it, is the membership. The programs that break it do so on the
  # BEAM too, at a moment that is held and not timed.
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, ModelCase, RealRuns, Scenario, TwoNodes}
  alias GlaPlus.Laws.Distributed
  alias Fix.Membership221, as: M
  alias Fix.Membership221.{Registry, Watcher}

  @moduletag :capture_log
  @moduletag timeout: 300_000
  @file_ "test/fixtures/membership221.ex"
  @law "GlaPlus.Laws.Distributed.membership_consistent/7"
  @news {M, :news}
  @members {M, :members}
  @registry {:pid, :registry}

  describe "the law on views made by hand" do
    # (a watcher's news and the membership are in the view as they are)
    def told(view, watcher), do: view.told[watcher]
    def in?(view, _watcher), do: view.members
    def apart?(view), do: view.apart

    defp view(told, members, extra \\ %{}) do
      Map.merge(%{told: %{w: told}, members: members, gla_settled: true, down: []}, extra)
    end

    # what the law finds, with the arguments its entry gives it
    defp found(view, opts \\ [], watchers \\ [nil: :w]) do
      {Distributed, :membership_consistent, args} =
        Laws.membership_consistent({__MODULE__, :told}, {__MODULE__, :in?}, watchers, opts)

      found = apply(Distributed, :misfits, [view | args])
      assert apply(Distributed, :membership_consistent, [view | args]) == (found == [])
      found
    end

    test "joins and leaves are applied in their order" do
      assert found(view({[], []}, [])) == []
      assert found(view({[:a], [join: [:b, :c], leave: [:a], join: [:a]]}, [:a, :b, :c])) == []
      assert found(view({[:a], [leave: [:a], join: [:a], leave: [:a]]}, [])) == []
    end

    test "a second join without a leave, a leave of one that is not in" do
      assert found(view({[:a], [join: [:b], join: [:c, :a]]}, [:a, :b, :c])) ==
               [{:joined_twice, :w, 2, :a}]

      assert found(view({[], [join: [:b, :b]]}, [:b])) == [{:joined_twice, :w, 1, :b}]
      assert found(view({[:a, :a], []}, [:a])) == [{:joined_twice, :w, 0, :a}]
      assert found(view({[:a], [leave: [:a], leave: [:a]]}, [])) == [{:never_in, :w, 2, :a}]
      # (the first one that does not fit)
      assert found(view({[], [leave: [:a], join: [:b, :b]]}, [])) == [{:never_in, :w, 1, :a}]
      # (whatever the membership is, and before all is settled)
      busy = %{gla_settled: false}
      assert found(view({[:a], [join: [:a]]}, nil, busy)) == [{:joined_twice, :w, 1, :a}]
    end

    test "the sum is not the membership" do
      assert found(view({[:a], [join: [:b]]}, [:a, :b, :c])) == [{:unknown, :w, nil, :c}]
      assert found(view({[:a], [leave: [:a]]}, [:a])) == [{:unknown, :w, 1, :a}]
      assert found(view({[:a], []}, [])) == [{:stale, :w, 0, :a}]

      assert found(view({[:a], [join: [:b], leave: [:b], join: [:b]]}, [:c])) ==
               [{:unknown, :w, nil, :c}, {:stale, :w, 0, :a}, {:stale, :w, 3, :b}]
    end

    test "a second snapshot replaces what the watcher had" do
      again = [join: [:b], snapshot: [:c], leave: [:c], join: [:b]]
      assert found(view({[:a], again}, [:b])) == []
      assert found(view({[:a], again}, [:a, :b])) == [{:unknown, :w, nil, :a}]
      assert found(view({[:a], [snapshot: [:c]]}, [])) == [{:stale, :w, 1, :c}]
    end

    test "nothing is compared before all is settled, or if one side is not known" do
      assert found(view({[:a], []}, [], %{gla_settled: false})) == []
      assert found(view(nil, [:a])) == []
      assert found(view({[:a], []}, nil)) == []
      # (a predicate instead)
      apart = [when: {__MODULE__, :apart?}]
      assert found(view({[:a], []}, [], %{apart: false}), apart) == []
      assert found(view({[:a], []}, [], %{apart: true}), apart) == [{:stale, :w, 0, :a}]
      # (a watcher of a node that is stopped)
      assert found(view({[:a], []}, [], %{down: [:n]}), [], n: :w) == []
    end

    test "ordered: and repeats:" do
      told = {[:a], [join: [:b, :c]]}
      assert found(view(told, [:c, :a, :b])) == []
      assert found(view(told, [:a, :b, :c]), ordered: true) == []
      assert found(view(told, [:b, :c, :a]), ordered: :newest_first) == []

      assert found(view(told, [:b, :c, :a]), ordered: true) ==
               [{:order, :w, [:a, :b, :c], [:b, :c, :a]}]

      twice = {[:a, :a], [join: [:a], leave: [:a]]}
      assert found(view(twice, [:a, :a]), repeats: true) == []
      assert found(view(twice, [:a]), repeats: true) == [{:stale, :w, 2, :a}]
      three = {[:a], [leave: [:a, :a]]}
      assert found(view(three, []), repeats: true) == [{:never_in, :w, 1, :a}]
    end

    test "each watcher is asked" do
      two = view({[], []}, [], %{told: %{v: {[:x], []}, w: {[], [leave: [:y]]}}})

      assert found(two, [], nil: :v, nil: :w) ==
               [{:stale, :v, 0, :x}, {:never_in, :w, 1, :y}]
    end

    test "the cover: something was told, and it is compared" do
      covers = fn view ->
        {Distributed, :covers_membership, args} =
          Laws.covers_membership({__MODULE__, :told}, {__MODULE__, :in?}, nil: :w)

        apply(Distributed, :covers_membership, [view | args])
      end

      assert covers.(view({[], [join: [:a]]}, [:a]))
      refute covers.(view({[:a], []}, [:a]))
      refute covers.(view(nil, [:a]))
      refute covers.(view({[], [join: [:a]]}, nil))
      refute covers.(view({[], [join: [:a]]}, [:a], %{gla_settled: false}))
    end

    test "what the law refuses" do
      watchers = [nil: :w]

      for args <- [
            [:news, @members, watchers],
            [@news, :state, watchers],
            [@news, @members, :w],
            [@news, @members, []],
            [@news, @members, watchers, [ordered: :last]],
            [@news, @members, watchers, [repeats: 1]],
            [@news, @members, watchers, [when: :linked]],
            [@news, @members, watchers, [grace: :none]]
          ],
          do: assert_raise(ArgumentError, fn -> apply(Laws, :membership_consistent, args) end)

      assert_raise ArgumentError, fn ->
        Laws.covers_membership(@news, @members, watchers, ordered: true)
      end

      # a node that the scenario does not have
      assert_raise ArgumentError, ~r/membership_consistent/, fn ->
        Scenario.new(%{
          name: "step221_node",
          clients: [alice: {M, :join, [:a]}],
          finally: [Laws.membership_consistent(@news, @members, left: :alice)]
        })
      end

      for {told, members, error} <- [
            {{[], [joined: [:a]]}, [], {:bad_notification, {:joined, [:a]}}},
            {[], [], {:not_a_snapshot_and_history, {__MODULE__, :told}, :w, []}},
            {{[], []}, :none, {:not_a_list, {__MODULE__, :in?}, :w, :none}}
          ],
          do: assert(catch_error(found(view(told, members))) == error)
    end
  end

  # ---- in the model

  defp run(name, scenario) do
    Check.run(
      Map.merge(
        %{name: "step221_#{name}", files: [@file_], clock: :quiet},
        Map.new(scenario)
      )
    )
  end

  defp passes(r), do: assert(r.kind == :pass and r.exhaustive, Check.format(r))

  defp fails(r) do
    assert {r.kind, r.property} == {:counterexample, @law}, Check.format(r)
    r.reason
  end

  # bob joins while alice asks who is in
  defp asks(how, extra \\ []) do
    law = Laws.membership_consistent(@news, @members, [nil: :alice], ordered: true)

    run(
      "asks_#{how}",
      Map.merge(
        %{
          servers: [registry: {Registry, :ok}, alice: {Watcher, {how, @registry}}],
          clients: [bob: {M, :join, [@registry]}],
          finally: [law],
          cover: [told: Laws.covers_membership(@news, @members, nil: :alice)]
        },
        Map.new(extra)
      )
    )
  end

  describe "a registry of our own" do
    @describetag :tlc

    test "the members first and the subscription after them: a join in between is lost" do
      assert fails(asks(:late)) =~
               "#PID<bob> is a member, and :alice has not heard of it: neither the snapshot nor a notification has it"
    end

    test "the subscription first: a join in between is told twice" do
      assert fails(asks(:early)) =~
               ":alice was told in notification 1 that #PID<bob> joined, and had it already"
    end

    test "both in one step: passes at the end, and in every state" do
      passes(asks(:once))
      law = Laws.membership_consistent(@news, @members, nil: :alice)

      leaves = [
        clients: [bob: {M, :join_leave, [@registry]}, carol: {M, :join, [@registry]}],
        invariants: [law],
        finally: []
      ]

      r = asks(:once, leaves)
      passes(r)
      # (the law adds no states)
      none = asks(:once, Keyword.merge(leaves, invariants: [], cover: []))
      assert r.stats.distinct == none.stats.distinct
    end

    @tag :full
    test "with signals on their way, and with one that is told nothing" do
      law = Laws.membership_consistent(@news, @members, nil: :alice)
      passes(asks(:once, async_signals: :all, invariants: [law]))
      assert fails(asks(:late, async_signals: :all, invariants: [law])) =~ "has not heard of it"
      r = asks(:once, clients: [bob: {Kernel, :self, []}])
      assert r.kind == :not_covered, Check.format(r)
    end
  end

  # the link between the registry (left) and the watcher (right) goes and
  # comes, and bob joins at any moment
  defp apart(how) do
    law = Laws.membership_consistent(@news, @members, right: :alice)

    run("apart_#{how}",
      servers: [registry: {Registry, :ok}, alice: {Watcher, {how, @registry}}],
      clients: [bob: {M, :join, [@registry]}, carol: {M, :cut, [:left]}],
      nodes: [left: [:registry, :bob], right: [:alice, :carol]],
      auto_connect: false,
      bounds: %{max_mailbox: 6},
      finally: [law, Laws.ends_linked([:left, :right])],
      # (cover: would ask every state, and cost the reduction of the steps of a node)
      cover_finally: [told: Laws.covers_membership(@news, @members, right: :alice)]
    )
  end

  describe "the registry on another node, and a link that comes back" do
    @describetag :tlc

    @tag :full
    test "a watcher that does not ask again misses what happened while apart" do
      assert fails(apart(:none)) =~ "#PID<bob> is a member, and :alice has not heard of it"
    end

    @tag :full
    test "one that asks again gets what the subscription before still sends, too" do
      assert fails(apart(:again)) =~
               ~r/:alice was told in notification \d that #PID<bob> joined, and had it already/
    end

    @tag :full
    test "one that asks again, and tells its subscriptions apart" do
      passes(apart(:full))
    end
  end

  # alice monitors a group while bob joins, lets carol join, and leaves
  defp pg(opts) do
    run(
      "pg",
      servers: [alice: {Watcher, :pg}],
      clients: [
        bob: {M, :pg_changes, [{:pid, :alice}, {:pid, :carol}]},
        carol: {M, :pg_watch, [{:pid, :alice}]}
      ],
      keep_alive: [:bob, :carol],
      bounds: %{max_spawns: 1},
      finally: [Laws.membership_consistent(@news, {M, :read}, [nil: :alice], opts)],
      cover: [told: Laws.covers_membership(@news, {M, :read}, nil: :alice)]
    )
  end

  describe ":pg.monitor/2 on one node" do
    @describetag :tlc

    test "the snapshot and the news after it are the members" do
      passes(pg([]))
    end

    @tag :full
    test "in their order, the newest first" do
      passes(pg(ordered: :newest_first))
      assert fails(pg(ordered: true)) =~ "in the order"
    end
  end

  # ---- on the BEAM

  describe "on the BEAM" do
    # The registry is suspended until the watcher's first call and then bob's
    # join are in its mailbox: the join is between the first call and what
    # the watcher does when it has the answer.
    defp held(how) do
      {:ok, registry} = GenServer.start_link(Registry, :ok)
      :ok = :sys.suspend(registry)
      {:ok, watcher} = GenServer.start_link(Watcher, {how, registry})
      M.queued(registry, 1)
      bob = Task.async(fn -> GenServer.call(registry, {:join, :bob}) end)
      M.queued(registry, 2)
      :ok = :sys.resume(registry)
      :ok = Task.await(bob)
      # (its second call has been answered when it answers this, and what the
      # registry has sent it is in its mailbox when the registry answers)
      _ = :sys.get_state(watcher)
      members = :sys.get_state(registry).members
      told = :sys.get_state(watcher).told
      :ok = GenServer.stop(watcher)
      :ok = GenServer.stop(registry)
      {Enum.reverse(told), members}
    end

    # what the law says of it
    defp law({[{:snapshot, first} | told], members}, opts \\ []),
      do: found(view({first, told}, members), opts)

    test "the join in between is lost, comes twice, or is told once" do
      late = held(:late)
      assert late == {[snapshot: []], [:bob]}
      assert law(late) == [{:unknown, :w, nil, :bob}]
      early = held(:early)
      assert early == {[snapshot: [:bob], join: [:bob]], [:bob]}
      assert law(early) == [{:joined_twice, :w, 1, :bob}]
      once = held(:once)
      assert once == {[snapshot: [], join: [:bob]], [:bob]}
      assert law(once) == []
    end

    test ":pg.monitor/2: the snapshot and the news after it" do
      {:ok, watcher} = GenServer.start_link(Watcher, :pg)
      other = spawn_link(fn -> receive(do: (:stop -> :ok)) end)
      :ok = :pg.join(:scope221, :red, other)
      :ok = GenServer.cast(watcher, :watch)
      # (it has monitored the group when it answers)
      {:members, members} = M.pg_changes(watcher, self())
      told = Enum.reverse(:sys.get_state(watcher).told)
      me = self()
      assert told == [snapshot: [other], join: [me], join: [me], leave: [me], join: [me]]
      assert law({told, members}, repeats: true) == []
      :ok = :pg.leave(:scope221, :red, [me, other])
      send(other, :stop)
      :ok = GenServer.stop(watcher)
    end

    test "two nodes: a join while they are apart, and one that is told late" do
      dir =
        Path.join(
          System.tmp_dir!(),
          "step221_#{System.pid()}_#{System.unique_integer([:positive])}"
        )

      on_exit(fn -> File.rm_rf!(dir) end)
      :ok = TwoNodes.compile(dir, [])
      :ok = ModelCase.write_fixture(dir, @file_)

      twice = [snapshot: [], snapshot: [:late], join: [:late]]

      for {left, right, told, misfits} <- [
            {:left_late, :right_none, [snapshot: []], [{:unknown, :w, nil, :late}]},
            {:left_late, :right_again, [snapshot: [], snapshot: [:late]], []},
            {:left_busy, :right_again_busy, twice, [{:joined_twice, :w, 2, :late}]},
            {:left_late, :right_full, [snapshot: [], snapshot: [:late]], []},
            {:left_busy, :right_full_busy, [snapshot: [], snapshot: [:late]], []}
          ] do
        real = RealRuns.two(dir, M, left, right, auto_connect: false)
        assert {{:ok, {seen, members}}, {:ok, seen}} = real
        assert {right, Enum.reverse(seen), members} == {right, told, [:late]}
        assert law({Enum.reverse(seen), members}) == misfits
      end
    end
  end
end
