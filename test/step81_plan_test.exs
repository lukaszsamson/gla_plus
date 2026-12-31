defmodule GlaPlus.Step81PlanTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Fuzz, Check}

  @moduletag :tlc
  @moduletag timeout: 600_000

  @tag :full
  test "large integer maps use hash traversal, and ordered iterators sort" do
    map = Map.new(-17..17, &{&1 * 1000, &1}) |> inspect(limit: :infinity)
    sources = ["Map.keys(v(#{map}))", ":maps.to_list(:maps.iterator(v(#{map}), :ordered))"]

    assert Fuzz.compare(sources,
             helpers: "  def v(x), do: Process.get(:absent, x)",
             bounds: %{min_int: -20000, max_int: 20000}
           ) == [:same, :same]
  end

  @tag :full
  test "two nodes have local names and tables and a disconnect can lose an in-flight request" do
    r =
      Check.run(%{
        name: "two_node_monitor",
        files: ["test/fixtures/plan.ex"],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.Plan, :node_client, [{:pid, :bob}]},
          bob: {Fix.Plan, :node_worker, [{:pid, :alice}]}
        ],
        keep_alive: [:alice, :bob],
        clock: :quiet,
        checks: [:one_outcome]
      })

    assert r.kind == :counterexample, Check.format(r)

    assert Enum.sort(for obs <- r.terminals, do: obs.bob) ==
             [{:ok, {false, true, [node: :right]}}, {:ok, {true, true, [node: :right]}}]

    assert Enum.all?(r.terminals, &(&1.alice == {:ok, {:noconnection, [], true, [node: :left]}}))
  end

  @tag :full
  test "a remote name identifies its node even if the name is unregistered" do
    r =
      Check.run(%{
        name: "two_node_remote_name",
        files: ["test/fixtures/plan.ex"],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.Plan, :reconnect_by_name, [{:pid, :bob}]},
          bob: {Fix.Plan, :idle, []}
        ],
        keep_alive: [:alice, :bob],
        checks: [:one_outcome]
      })

    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

    assert Enum.sort(for obs <- r.terminals, do: obs.alice) == [
             {:ok, {true, false}},
             {:ok, {true, true}}
           ]
  end

  defp cluster(name, left, right, opts \\ []) do
    scenario = %{
      name: name,
      files: ["test/fixtures/plan.ex"],
      nodes: [left: [:alice], right: [:bob]],
      clients: [alice: {Fix.Plan, left, [{:pid, :bob}]}, bob: {Fix.Plan, right, [{:pid, :alice}]}],
      keep_alive: [:alice, :bob],
      checks: [:one_outcome]
    }

    Check.run(Map.merge(scenario, Map.new(opts)))
  end

  @tag :full
  test "a peer scope receives joins and leaves independently of the caller" do
    r = cluster("pg_cluster", :pg_publisher, :pg_reader, allow_crash: true)
    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
    assert Enum.all?(r.terminals, &(&1.alice == {:ok, []}))

    {read, ended} = r.terminals |> Enum.map(& &1.bob) |> Enum.split_with(&match?({:ok, _}, &1))
    assert Enum.sort(read) == for(a <- [false, true], b <- [false, true], do: {:ok, {a, b, []}})

    # the publisher leaves while the scopes meet (docs/STEP41.md, step 220)
    assert ended ==
             if(System.otp_release() < "29",
               do: [{:exit, {{:badkey, :workers}, []}}],
               else: []
             )
  end

  @tag :full
  test "a reconnected scope rediscovers the group without losing its local member" do
    r = cluster("pg_reconnect", :pg_anchor, :pg_reconnect)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, :ok}, bob: {:ok, true}}]
  end

  @tag :full
  test "a finite retry can expire before or after a remote holder releases the lock" do
    r =
      cluster("global_retry", :timed_lock_owner, :retry_lock,
        clock: :quiet,
        bounds: %{max_int: 250}
      )

    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
    assert Enum.sort(for obs <- r.terminals, do: obs.bob) == [{:ok, false}, {:ok, true}]
  end

  @tag :full
  test "an unlimited retry can acquire the lock after its holder releases it" do
    r = cluster("global_wait", :timed_lock_owner, :wait_for_lock)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, true}, bob: {:ok, true}}]
  end

  @tag :full
  test "competing two-node locks may both roll back" do
    r = cluster("global_compete", :race_lock, :race_lock)
    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

    assert Enum.sort(for obs <- r.terminals, do: {obs.alice, obs.bob}) == [
             {{:ok, false}, {:ok, false}},
             {{:ok, false}, {:ok, true}},
             {{:ok, true}, {:ok, false}}
           ]
  end

  test "a partition releases the remote holder when the lock server sees its DOWN" do
    r = cluster("global_disconnect", :lock_on_peer, :lock_after_disconnect)
    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
    assert Enum.sort(for obs <- r.terminals, do: obs.bob) == [{:ok, false}, {:ok, true}]
  end

  @tag :full
  test "a refused two-node lock releases its partial acquisition" do
    r = cluster("global_cluster", :lock_owner, :lock_client)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, :ok}, bob: {:ok, {false, true, true}}}]
  end

  @tag :full
  test "an explicit remote lock request reconnects and sees the peer's existing lock" do
    r = cluster("global_reconnect_lock", :lock_owner, :reconnect_lock)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, :ok}, bob: {:ok, {false, [:left]}}}]
  end

  test "global names can be looked up, replaced and removed from the peer" do
    r = cluster("global_names", :global_owner, :global_client)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, :ok}, bob: {:ok, {true, :undefined}}}]
  end

  # The challenger's name server can still list the owner's node when
  # the challenger registers: the nodedown can come after the name is
  # gone. The registration then connects to the owner's node and
  # replaces the name there (global.erl, ins_name) without a conflict,
  # and the challenger waits for one for ever: the check ends with that
  # run, which two real nodes show as well (test/step83_two_nodes_beam_test.exs).
  # Every run that does finish has resolved the conflict. (The
  # registration was also refused, `:no`, when the names were exchanged
  # first. No node does that: the challenger's node is the larger one,
  # so its registrar has the lock of its own node before it connects,
  # and the exchange needs that lock.)
  defp stale(r) do
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
    assert Enum.uniq(r.terminals) == [%{alice: {:ok, :ok}, bob: {:ok, {:yes, true}}}]
  end

  @tag :full
  test "a name conflict on reconnect uses the smaller node's resolver" do
    r = cluster("global_name_conflict", :partition_owner, :partition_challenger)
    stale(r)
  end

  @tag :full
  test "the default resolver kills the losing name owner on reconnect" do
    r =
      cluster("global_default_resolver", :default_owner, :default_challenger,
        expect_exit: [spawned1: :killed],
        bounds: %{max_spawns: 1}
      )

    stale(r)
  end

  @tag :full
  test "a caller-supplied conflict resolver runs on the owner's node" do
    r = cluster("global_custom_resolver", :custom_owner, :custom_challenger, clock: :quiet)
    stale(r)
  end

  @tag :full
  test "multi_call ignores a refusal if a disconnect loses the reply" do
    r = cluster("global_lost_reply", :lock_disconnect_race, :lock_reply_race)
    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
    assert Enum.sort(for obs <- r.terminals, do: obs.bob) == [{:ok, false}, {:ok, true}]
  end

  test "a GenServer can start, be called and stop under a global name" do
    r =
      Check.run(%{
        name: "global_named_server",
        files: ["test/fixtures/counter.ex", "test/fixtures/plan.ex"],
        clients: [alice: {Fix.Plan, :named_server, []}],
        checks: [:one_outcome],
        bounds: %{max_spawns: 1}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, {42, nil}}}]
  end

  @tag :full
  test "Task.Supervised.stream/7 from the installed Elixir" do
    r =
      Check.run(%{
        name: "source_task_stream",
        files: ["test/fixtures/async_stream.ex"],
        clients: [c1: {Fix.AS, :basic, []}],
        keep_alive: [:c1],
        task_stream: :source,
        clock: :quiet,
        checks: [:one_outcome],
        bounds: %{max_mailbox: 8, max_spawns: 5}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{c1: {:ok, [ok: 2, ok: 4, ok: 6]}}]
  end

  test "lifecycle events identify the creator and order a child's start before its exit" do
    r =
      Check.run(%{
        name: "lifecycle_events",
        files: ["test/fixtures/plan.ex"],
        clients: [c1: {Fix.Plan, :start_worker, []}],
        keep_alive: [:c1],
        lifecycle: true,
        bounds: %{max_spawns: 1},
        finally: [{Fix.Plan, :saw_worker}]
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end
end
