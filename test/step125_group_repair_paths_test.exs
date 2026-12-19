defmodule GlaPlus.Step125GroupRepairPathsTest do
  @moduledoc """
  phoenixframework/group (054b6cc, unmodified; see step 90): two items
  that steps 98, 102 and 111 left open. docs/STEP41.md, "Step 125", has
  the bounds, the numbers and what is argued only.

    1. A registration that was taken back before the nodes had a link,
       and the other node repaired by the journal or by a snapshot. a
       registers "k"; b registers it later and unregisters it; the link
       is made. One law (`owner_keeps/0`): who registered "k", was
       answered :ok, lives and did not give it up has it at the end, on
       both nodes. It holds when a is sent a snapshot and is false when
       a is sent b's journal. `cover_finally:` says that a was repaired
       the way the scenario is about, and two real nodes do the same
       steps (Fix.GroupWithdrawnSteps is the data of both). Step 146
       compares claims and owners after identical client operations.
       Neither path brings back b's withdrawn claim.
    2. A probe whose answers are lost. The left shard 0's lease of the
       right node ends and it probes; the right shard 0's hello, heads
       and "ready" are refused by a busy link. Only the probe of the
       next turn, the "ready" it is answered with and the request for
       the hello that a "ready" without a route makes
       (`replica_hello_request`) bring the right client's member back.
       `cover_finally:` says that the answers were lost and that each of
       these was sent; a copy that does not ask for the hello breaks the
       law.

  Item 2 takes about three minutes of TLC a search and is `:slow`.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Loader, TwoNodes, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_500_000
  @compile {:no_warn_undefined,
            [
              Fix.GroupEts,
              Fix.GroupPrune,
              Fix.GroupTwo,
              Fix.GroupLostHello,
              Fix.GroupLostHelloProps,
              Fix.GroupRestartSnapshot,
              Fix.GroupWithdrawn,
              Fix.GroupWithdrawnProps,
              Fix.GroupWithdrawnSteps
            ]}

  @modules [
    Group,
    Group.Replica,
    Group.Replica.Data,
    Group.Replica.WireProtocol,
    Group.Replica.Snapshot,
    Group.Transport.DistErl,
    Group.Transport,
    Group.Event
  ]

  @withdrawn_files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_three.ex",
    "test/fixtures/group_restart_snapshot.ex",
    "test/fixtures/group_repair_paths.ex",
    "test/fixtures/group_withdrawn.ex"
  ]
  @steps "test/fixtures/group_withdrawn_steps.ex"

  @lost_files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_restart.ex",
    "test/fixtures/group_issue32.ex",
    "test/fixtures/group_issue33.ex",
    "test/fixtures/group_data_proc.ex",
    "test/fixtures/group_lost_hello.ex"
  ]

  setup_all do
    ebin = Upstream.ebin(:group)
    Logger.configure(level: :none)
    Enum.each(Enum.uniq(@withdrawn_files ++ @lost_files) ++ [@steps], &Loader.compile_file/1)

    dir =
      Path.join(System.tmp_dir!(), "gla_group_withdrawn_#{System.unique_integer([:positive])}")

    :ok =
      TwoNodes.compile(dir, [
        "test/fixtures/group_peer_run.ex",
        @steps,
        "test/fixtures/group_withdrawn_peer.ex"
      ])

    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, ebin: ebin, dir: dir}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP125_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{inspect(r.cover)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  # A copy of the checkout with each `{file, from, to}` replaced; `from`
  # has to occur exactly once.
  defp copy(name, changes) do
    Upstream.patched_ebin(:group, name, fn dir ->
      for {file, from, to} <- changes do
        path = Path.join(dir, file)
        source = File.read!(path)
        [_before, _after] = String.split(source, from)
        File.write!(path, String.replace(source, from, to))
      end
    end)
  end

  ## 1. A registration that was taken back: by the journal, by a snapshot

  # snapshot.ex:4, `@max_frame_counter` (a size only), as in steps 97 and
  # 111: TLC has no number that big
  defp snapshot_ebin do
    copy("frame-counter-million", [
      {"lib/group/replica/snapshot.ex", "@max_frame_counter 18_446_744_073_709_551_615",
       "@max_frame_counter 1_000_000"}
    ])
  end

  defp withdrawn(name, opts \\ []) do
    {tag, opts} = Keyword.pop(opts, :tag, "")
    props = Fix.GroupWithdrawnProps
    {a, b} = Fix.GroupWithdrawnSteps.steps(name)
    client = &{Fix.GroupWithdrawn, :client, [{:pid, :acl}, {:pid, :bcl}, &1]}

    report(
      "#{name}#{tag}",
      Check.run(
        Map.merge(
          %{
            name: "group_withdrawn_#{name}#{tag}",
            ebin: [snapshot_ebin()],
            files: @withdrawn_files,
            modules: @modules,
            clients: [acl: client.(a), bcl: client.(b)],
            nodes: [a: [:acl], b: [:bcl]],
            links: [],
            auto_connect: false,
            keep_alive: [:acl, :bcl],
            node_steps: :together,
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupTwo.stubs())
              |> Map.merge(Fix.GroupPrune.stubs())
              |> Map.merge(Fix.GroupWithdrawn.stubs(Fix.GroupWithdrawnSteps.max_entries(name)))
              |> Map.drop(Fix.GroupRestartSnapshot.unstub()),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            observe: {props, :answers},
            cover_finally: [path(name)],
            bounds: %{
              max_mailbox: 8,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: 2,
              max_stack: 32,
              max_timer_fires: 8
            },
            timeout: 900,
            workers: 4,
            translate_timeout: 600
          },
          Map.new(opts)
        )
      )
    )
  end

  # how a has to be repaired for the scenario to be about what it says
  defp path(:snapshot), do: {:a_by_a_snapshot, {Fix.GroupWithdrawnProps, :a_by_a_snapshot}}
  defp path(_name), do: {:a_by_the_journal, {Fix.GroupWithdrawnProps, :a_by_the_journal}}

  # The law of every scenario here: who registered "k", was answered :ok,
  # lives and did not give it up has it at the end, on both nodes.
  defp owner_keeps do
    Laws.live_owner_kept({Fix.GroupWithdrawnProps, :held}, {Fix.GroupWithdrawnProps, :owner},
      a: :acl,
      b: :bcl
    )
  end

  describe "1. a later registration taken back before the link" do
    @tag item: :withdrawn
    test "repaired by a snapshot: a keeps its key" do
      r = withdrawn(:snapshot, finally: [owner_keeps()])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [%{name: :a_by_a_snapshot, status: :reached}] = r.cover
      assert r.terminals == [Fix.GroupWithdrawnProps.expected(:snapshot)]
    end

    @tag item: :withdrawn
    test "repaired by the journal: a loses it, one outcome" do
      r = withdrawn(:journal)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [%{name: :a_by_the_journal, status: :reached}] = r.cover
      assert r.terminals == [Fix.GroupWithdrawnProps.expected(:journal)]
    end

    @tag item: :withdrawn_law
    test "repaired by the journal: the law is false" do
      r = withdrawn(:journal, tag: "_law", finally: [owner_keeps()], observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "GlaPlus.Laws.Distributed.live_owner_kept/5"
    end

    # the steps of the snapshot scenario, with a journal that has all
    # four records
    @tag :slow
    @tag item: :long_journal
    test "the same withdrawal leaves a with its key only after a snapshot" do
      assert Fix.GroupWithdrawnSteps.steps(:snapshot) ==
               Fix.GroupWithdrawnSteps.steps(:long_journal)

      props = Fix.GroupWithdrawnProps
      law = Laws.no_resurrection({props, :withdrawn}, {props, :present})
      opts = [finally: [law], observe: {props, :registrations}]
      snapshot = withdrawn(:snapshot, opts ++ [tag: "_registrations"])
      journal = withdrawn(:long_journal, opts ++ [tag: "_registrations"])

      for r <- [snapshot, journal], do: assert(r.kind == :pass and r.exhaustive, Check.format(r))
      assert [%{name: :a_by_a_snapshot, status: :reached}] = snapshot.cover
      assert [%{name: :a_by_the_journal, status: :reached}] = journal.cover
      assert snapshot.terminals == [{{[:a], :a}, {[:a], :a}}]
      assert journal.terminals == [{{[], nil}, {[], nil}}]
      refute Laws.repair_equivalent?(snapshot, journal)
    end

    @tag :slow
    @tag item: :long_journal
    test "the snapshot's steps with the default journal: a loses it" do
      r = withdrawn(:long_journal)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [%{name: :a_by_the_journal, status: :reached}] = r.cover
      assert r.terminals == [Fix.GroupWithdrawnProps.expected(:long_journal)]

      r = withdrawn(:long_journal, tag: "_law", finally: [owner_keeps()], observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "GlaPlus.Laws.Distributed.live_owner_kept/5"
    end
  end

  ## 2. A probe whose answers are lost

  # Two nodes with two shards each, started one after the other. The
  # right client joins "room" at 100. From 500 the shards 1 take no
  # message (as in step 109). At 500 the left shard 0 is told the time
  # 20 s (a lease is 15 s); its turn at 1000 ends the lease of the right
  # lane 0 and probes again, with epoch 1. The right shard 0 is told at
  # 600 that its link is busy for `busy` sends. Its answers to the probe
  # are, in this order, its hello, its heads and "ready". The left shard
  # has three turns (1000, 2000, 3000), the right one two (1030, 2030).
  # Read at 4000.
  # (`more`: steps before the reads.)
  defp left(more) do
    [{:sleep, 500}, {:hold_b, 20_000}, {:ask, :note}, {:ask, {:clock, 20_000}}, {:sleep, 3500}] ++
      more ++ [{:answer, :has}, {:answer, :notes}]
  end

  defp right(busy, more) do
    [{:sleep, 100}, {:join, "room"}, {:sleep, 400}, {:hold_b, 20_000}, {:sleep, 100}] ++
      [{:ask, :note}, {:ask, {:busy, busy}}, {:sleep, 3500}] ++
      more ++ [{:answer, :has}, {:answer, :notes}]
  end

  defp lost(name, ebin, opts \\ []) do
    {busy, opts} = Keyword.pop(opts, :busy, 3)
    {{lturns, rturns}, opts} = Keyword.pop(opts, :turns, {3, 2})
    {{lmore, rmore}, opts} = Keyword.pop(opts, :more, {[], []})
    props = Fix.GroupLostHelloProps
    shard = Fix.GroupLostHelloShard

    report(
      name,
      Check.run(
        Map.merge(
          %{
            name: "group_lost_hello_#{name}",
            ebin: [ebin],
            files: @lost_files,
            modules: @modules,
            shared_ets: true,
            servers: [
              ldata: {Fix.GroupDataServer, {1, 2, 0}},
              rdata: {Fix.GroupDataServer, {2, 2, 30}},
              lshard: {shard, {lturns, {1, {:pid, :ldata}, 0, 2, 1_000, 0}}},
              rshard: {shard, {rturns, {2, {:pid, :rdata}, 0, 2, 1_000, 30}}},
              lshardb: {shard, {0, {1, {:pid, :ldata}, 1, 2, 1_000, 10}}},
              rshardb: {shard, {0, {2, {:pid, :rdata}, 1, 2, 1_000, 40}}}
            ],
            clients: [
              lcl: {Fix.GroupLostHello, :client, [left(lmore)]},
              rcl: {Fix.GroupLostHello, :client, [right(busy, rmore)]}
            ],
            nodes: [
              left: [:ldata, :lshard, :lshardb, :lcl],
              right: [:rdata, :rshard, :rshardb, :rcl]
            ],
            keep_alive: [:lcl, :rcl],
            node_steps: :together,
            stubs: Map.merge(Fix.GroupEts.stubs(), Fix.GroupLostHello.stubs()),
            clock: :quiet,
            observe: {props, :answers},
            finally: [{props, :member_on_both}],
            cover_finally: [lost: {props, :lost}, made_again: {props, :made_again}],
            bounds: %{
              max_mailbox: 12,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: 2,
              max_timer_fires: 24
            },
            timeout: 900,
            workers: 4,
            translate_timeout: 600
          },
          Map.new(opts)
        )
      )
    )
  end

  # replica.ex:1309, in the clause for `peer_connect_ack`: a "ready" that
  # finds no route does not ask for the hello (Group before its 0.3.1)
  defp asks_for_no_hello do
    copy("mutant-ready-asks-for-no-hello", [
      {"lib/group/replica.ex",
       """
             route_missing? =
               route_ready? and Map.get(state.remote_shards, remote_node) != remote_pid
       """,
       """
             route_missing? =
               false and route_ready? and Map.get(state.remote_shards, remote_node) != remote_pid
       """}
    ])
  end

  # (three to four minutes of TLC each)
  describe "2. the answers to a probe are lost" do
    @describetag :slow

    @tag item: :lost
    test "the probe is made again, the hello asked for, and the member is back", %{ebin: ebin} do
      r = lost("code", ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [%{name: :lost, status: :reached}, %{name: :made_again, status: :reached}] = r.cover
      assert r.terminals == [Fix.GroupLostHelloProps.expected()]
    end

    # nothing is lost: the law holds with no second hello, and the check
    # says that what it is for did not happen
    @tag item: :not_lost
    test "the same with a link that is never busy: no pass", %{ebin: ebin} do
      r = lost("never_busy", ebin, busy: 0)
      assert r.kind == :not_covered, Check.format(r)

      assert [%{name: :lost, status: :not_reached}, %{name: :made_again, status: :not_reached}] =
               r.cover
    end

    @tag item: :lost_mutant
    test "a copy that does not ask for the hello: the law is false" do
      r = lost("mutant", asks_for_no_hello())
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupLostHelloProps.member_on_both/1"
    end

    # ... until the right shard's lease of the left node ends too (it was
    # sent no heartbeat: the left shard has no route to it). It is told
    # the time 20 s at 4100, probes at its fifth turn (5030), and its
    # sixth sends its heads again, which the fifth may have sent before
    # the left shard had its hello. Read at 7000.
    @tag item: :lost_mutant_lease
    test "the same copy, after the other side's lease has ended: the member is back" do
      r =
        lost("mutant_lease", asks_for_no_hello(),
          turns: {5, 6},
          more: {[{:sleep, 3000}], [{:ask, {:clock, 20_000}}, {:sleep, 3000}]},
          cover_finally: [lost: {Fix.GroupLostHelloProps, :lost}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [%{name: :lost, status: :reached}] = r.cover
    end
  end

  describe "1. the same steps on two real nodes" do
    for name <- [:journal, :snapshot, :long_journal] do
      @tag real: name
      test "#{name}", %{dir: dir} do
        assert TwoNodes.run(
                 dir,
                 Fix.GroupWithdrawnPeer,
                 :"#{unquote(name)}_a",
                 :"#{unquote(name)}_b",
                 auto_connect: false
               ) ==
                 Fix.GroupWithdrawnProps.expected(unquote(name))
      end
    end
  end
end
