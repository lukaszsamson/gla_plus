Code.require_file("fixtures/orphans212.ex", __DIR__)

defmodule GlaPlus.Step212OrphansTest do
  # Laws.no_orphan_workers/3: a worker that no owner knows, and an owner that has a
  # child that is dead. The programs that break it do so on the BEAM too.
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Scenario}
  alias Fix.Orphans212, as: O

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @law "GlaPlus.Laws.Distributed.no_orphan_workers/6"
  @children {O, :children}
  @owner {:pid, :owner}
  @both [take: [:a212], lose: [:b212]]

  defp run(name, scenario) do
    Check.run(
      Map.merge(
        %{name: "step212_#{name}", files: ["test/fixtures/orphans212.ex"], clock: :quiet},
        Map.new(scenario)
      )
    )
  end

  # the server of the scenario, and a client for each {function, arguments}
  defp owner(name, how, clients, extra) do
    clients =
      for {{fun, args}, i} <- Enum.with_index(clients),
          do: {:"client#{i}", {O, fun, [@owner | args]}}

    run(
      name,
      Map.merge(
        %{
          servers: [owner: {O, how}],
          clients: clients,
          invariants: [Laws.no_orphan_workers(@children, nil: :owner)],
          cover: [one_ran: Laws.covers_workers(@children, nil: :owner)]
        },
        Map.new(extra)
      )
    )
  end

  defp passes(r), do: assert(r.kind == :pass and r.exhaustive, Check.format(r))

  defp fails(r) do
    assert {r.kind, r.property} == {:counterexample, @law}, Check.format(r)
    r.reason
  end

  describe "a server that keeps a record of what it starts" do
    test "passes in every state in which it is at rest" do
      r = owner("right", :right, @both, [])
      passes(r)
      # (the law adds no states)
      assert r.stats.distinct == owner("no_law", :right, @both, invariants: []).stats.distinct
    end

    test "an orphan: the record goes, and the start that was to replace it says :ignore" do
      assert fails(owner("forgets", :forgets, @both, [])) =~
               ~r/spawned\d \(started in step \d+\) is alive and no owner has it as a child/
    end

    test "a dead child: the record of a process that has ended stays" do
      assert fails(owner("keeps", :keeps, @both, [])) =~
               ~r/:owner has the child spawned\d, which is dead \(it ended in step \d+\)/
    end

    @tag :full
    test "at the end of a run, and while the news of an end is on its way" do
      ended = [invariants: [], finally: [Laws.no_orphan_workers(@children, nil: :owner)]]
      passes(owner("right_end", :right, @both, ended))
      assert fails(owner("forgets_end", :forgets, @both, ended)) =~ "no owner has it"
      assert fails(owner("keeps_end", :keeps, @both, ended)) =~ "which is dead"
      passes(owner("right_async", :right, @both, async_signals: true))
    end

    test "between the start and the record: excused, but for grace: :none" do
      law = Laws.no_orphan_workers(@children, [nil: :owner], grace: :none)
      reason = fails(owner("window", :right, [take: [:a212]], invariants: [law]))
      assert reason =~ "no owner has it as a child"
    end

    @tag :full
    test "a process that is nobody's child is an orphan, but for one of keep:" do
      assert fails(owner("stray", :right, [stray: []], [])) =~ "no owner has it"
      law = Laws.no_orphan_workers(@children, [nil: :owner], keep: {O, :strays})
      passes(owner("stray_kept", :right, [stray: []], invariants: [law]))
    end

    @tag :full
    test "nobody starts a child: the law holds, and the cover says so" do
      r = owner("nobody", :right, [], clients: [alice: {O, :nothing, []}])
      assert r.kind == :not_covered, Check.format(r)
    end

    @tag :full
    test "an owner started during the run, with its records in a table" do
      passes(
        run("table",
          clients: [alice: {O, :with_table, []}],
          keep_alive: [:alice],
          shared_ets: true,
          invariants: [Laws.no_orphan_workers({O, :in_table}, nil: :owner212)],
          cover: [one_ran: Laws.covers_workers({O, :in_table}, nil: :owner212)]
        )
      )
    end

    test "on the BEAM: the orphan is alive and not listed, the dead child is listed" do
      for {how, orphan?, dead?} <- [
            {:right, false, false},
            {:forgets, true, false},
            {:keeps, false, true}
          ] do
        {:ok, owner} = GenServer.start(O, how)
        :ignore = O.take(owner, :a212)
        worker = Process.whereis(:a212)
        {:ok, gone} = GenServer.call(owner, {:start, :b212})
        ref = Process.monitor(gone)
        GenServer.cast(gone, :stop)
        assert_receive {:DOWN, ^ref, _, _, :normal}
        listed = GenServer.call(owner, :list)
        assert Process.alive?(worker)
        assert {how, worker not in listed} == {how, orphan?}
        assert {how, gone in listed} == {how, dead?}

        for pid <- [owner, worker] do
          ref = Process.monitor(pid)
          Process.exit(pid, :kill)
          assert_receive {:DOWN, ^ref, _, _, _}
        end
      end
    end
  end

  describe "OTP's supervisors" do
    defp otp(name, client, instances, extra) do
      run(
        name,
        Map.merge(
          %{
            clients: [alice: {O, client, []}],
            keep_alive: [:alice],
            bounds: %{max_spawns: 8, min_int: -100, max_int: 5000},
            invariants: [Laws.no_orphan_workers(:supervisor, instances)],
            cover: [one_ran: Laws.covers_workers(:supervisor, instances)]
          },
          Map.new(extra)
        )
      )
    end

    test "DynamicSupervisor: children that end, are stopped, and stay" do
      passes(otp("dynamic", :dynamic, [nil: :dyn212], []))
    end

    test "a DynamicSupervisor under a Supervisor, whose child is started again" do
      passes(otp("tree", :tree, [nil: :sup212], []))
    end

    @tag :full
    test "simple_one_for_one" do
      passes(otp("simple", :simple, [nil: :simple212], []))
    end

    # (in the model only: DynamicSupervisor is not replaced on the BEAM)
    test "a DynamicSupervisor that does not remove the record of a child that ended" do
      stubs = %{{DynamicSupervisor, :delete_child, 2} => {O, :not_deleted}}
      reason = fails(otp("dynamic_keeps", :dynamic, [nil: :dyn212], stubs: stubs))
      assert reason =~ "which is dead"
    end

    @tag :full
    test "on two nodes, one supervisor of the same name on each" do
      nodes = fn name, instances ->
        run(name,
          clients: [alice: {O, :single, []}, bob: {O, :single, []}],
          nodes: [left: [:alice], right: [:bob]],
          keep_alive: [:alice, :bob],
          node_steps: :together,
          bounds: %{max_spawns: 8, min_int: -100, max_int: 5000},
          finally: [Laws.no_orphan_workers(:supervisor, instances)],
          cover: [one_ran: Laws.covers_workers(:supervisor, right: :dyn212)]
        )
      end

      passes(nodes.("nodes", left: :dyn212, right: :dyn212))
      # (that of the left is not that of the right)
      assert fails(nodes.("nodes_one", left: :dyn212)) =~ "no owner has it"
    end
  end

  test "what the law refuses" do
    for args <- [
          [:supervisors, [nil: :a]],
          [:supervisor, :a],
          [:supervisor, []],
          [:supervisor, [nil: :a], [grace: 1]],
          [:supervisor, [nil: :a], [keep: :kept]],
          [:supervisor, [nil: :a], [allow: []]]
        ],
        do: assert_raise(ArgumentError, fn -> apply(Laws, :no_orphan_workers, args) end)

    # a node that the scenario does not have
    assert_raise ArgumentError, ~r/no_orphan_workers/, fn ->
      Scenario.new(%{
        name: "step212_node",
        clients: [alice: {O, :nothing, []}],
        finally: [Laws.no_orphan_workers(:supervisor, left: :sup212)]
      })
    end
  end

  @tag :full
  test "a function that does not return processes stops the check" do
    for {fun, says} <- [no_list: "not_a_list", no_pids: "not_a_process"] do
      r =
        owner("#{fun}", :right, [],
          clients: [alice: {O, :nothing, []}],
          cover: [],
          invariants: [Laws.no_orphan_workers({O, fun}, nil: :owner)]
        )

      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ says and r.reason =~ "#{fun}"
    end
  end
end
