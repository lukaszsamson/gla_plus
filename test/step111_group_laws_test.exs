defmodule GlaPlus.Step111GroupLawsTest do
  @moduledoc """
  phoenixframework/group (054b6cc, unmodified; see step 90) across
  restarts and repairs: four laws, each on a scenario of its own and on
  a copy of Group with one change that the law finds. docs/STEP41.md,
  "Step 111", has the bounds, the numbers and what each one covers.

    1. Two halts of one node: b halts and starts again twice
       (`restart:` with two entries). `:no_stale_incarnation`, and
       `GlaPlus.Laws.holders_alive/3`: after the third incarnation is up
       and linked, neither a nor b3 has a member of "room", an owner or
       a claim of "k" that is a process of the first or the second.
    2. Journal repair and snapshot repair: step 94's conflict across a
       partition, two records a side while apart, the snapshot code the
       code's own. One law (Fix.GroupRepairPathsProps.repaired_alike/1)
       on the journal (the default journal) and on the snapshot path (a
       journal of one record); counters in the shards say which path
       each took. Both end the same.
    3. A registration answered :ok survives a kill of its shard at any
       moment and the shard's start (`live_owner_kept/4`), Data a
       process of its own (step 109), one node.
    4. After a shard of one node is killed and started again, a
       registration made on that node is on the other one
       (`live_owner_kept/4` over both nodes), Data a process on each.

  Every search of the file but one takes more than a minute of TLC and
  is tagged `:slow`; the default set is the entry of the new law and
  item 4's copy that is found in seconds.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Loader, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 2_700_000
  @compile {:no_warn_undefined,
            [
              Fix.GroupEts,
              Fix.GroupPrune,
              Fix.GroupTwo,
              Fix.GroupRestart,
              Fix.GroupRestartSnapshot,
              Fix.GroupIssue32,
              Fix.GroupDataProc,
              Fix.GroupDataServer,
              Fix.GroupTwoHalts,
              Fix.GroupTwoHaltsProps,
              Fix.GroupRepairPaths,
              Fix.GroupRepairPathsProps,
              Fix.GroupRepairShard,
              Fix.GroupAckCrash,
              Fix.GroupAckCrashProps,
              Fix.GroupAckShard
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

  @halts_files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_restart.ex",
    "test/fixtures/group_node_restart.ex",
    "test/fixtures/group_node_restart_steps.ex",
    "test/fixtures/group_two_halts.ex"
  ]

  @repair_files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_restart_snapshot.ex",
    "test/fixtures/group_repair_paths.ex"
  ]

  @crash_files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_restart.ex",
    "test/fixtures/group_issue32.ex",
    "test/fixtures/group_issue33.ex",
    "test/fixtures/group_data_proc.ex",
    "test/fixtures/group_ack_crash.ex"
  ]

  setup_all do
    ebin = Upstream.ebin(:group)
    Logger.configure(level: :none)
    Enum.each(Enum.uniq(@halts_files ++ @repair_files ++ @crash_files), &Loader.compile_file/1)
    {:ok, ebin: ebin}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP111_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  # A copy of the checkout with one piece of `file` replaced; `from` has
  # to occur exactly once. (A change before replica.ex:3599 keeps the
  # number of lines: the anti-entropy timer is held by its line.)
  defp mutant(name, from, to, file \\ "lib/group/replica.ex") do
    Upstream.patched_ebin(:group, name, fn dir ->
      path = Path.join(dir, file)
      source = File.read!(path)
      [_before, _after] = String.split(source, from)
      File.write!(path, String.replace(source, from, to))
    end)
  end

  describe "GlaPlus.Laws.holders_alive/3" do
    @tag :laws
    test "is an entry of the function of the view, with its instances" do
      assert Laws.holders_alive({Fix.GroupTwoHaltsProps, :holders}, a: :acl, b: :bcl3) ==
               {GlaPlus.Laws.Distributed, :holders_alive,
                [{Fix.GroupTwoHaltsProps, :holders}, [a: :acl, b: :bcl3], :linked]}

      assert {_, _, [_, _, :always]} =
               Laws.holders_alive({Fix.GroupTwoHaltsProps, :holders}, [a: :acl], when: :always)

      # (by apply: the type checker sees the bad argument too)
      assert_raise ArgumentError, fn -> apply(Laws, :holders_alive, [:holders, [a: :acl]]) end

      assert_raise ArgumentError, fn ->
        apply(Laws, :holders_alive, [{Fix.GroupTwoHaltsProps, :holders}, []])
      end
    end
  end

  ## 1. Two halts of one node

  # Step 101's shards and clients (Fix.GroupNodeRestart), with b halted
  # and started twice: :bcl2 is the client of the second incarnation,
  # :bcl3 of the third (Fix.GroupTwoHalts.steps/0 has the moments).
  defp halts(name, ebin, opts) do
    {a, b, b2, b3} = Fix.GroupTwoHalts.steps()
    clients = {{:pid, :acl}, {:pid, :bcl}}
    client = &{Fix.GroupTwoHalts, :client, [&1, clients, &2]}
    props = Fix.GroupTwoHaltsProps

    report(
      name,
      Check.run(
        Map.merge(
          %{
            name: "group_two_halts_#{name}",
            ebin: [ebin],
            files: @halts_files,
            modules: @modules,
            clients: [acl: client.(:a, a), bcl: client.(:b, b)],
            nodes: [a: [:acl], b: [:bcl]],
            links: [{:a, :b}],
            restart: [b: [bcl2: client.(:b2, b2)], b: [bcl3: client.(:b2, b3)]],
            keep_alive: [:acl, :bcl, :bcl2, :bcl3],
            stubs: Map.merge(Fix.GroupEts.stubs(), Fix.GroupRestart.stubs()),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            observe: {props, :answers},
            checks: [:no_stale_incarnation],
            finally: [
              Laws.holders_alive({props, :holders}, a: :acl, b: :bcl3),
              {props, :outcome}
            ],
            bounds: %{
              max_mailbox: 8,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: 4,
              max_stack: 32,
              max_timer_fires: 8
            },
            timeout: 1400,
            workers: 4,
            translate_timeout: 400
          },
          Map.new(opts)
        )
      )
    )
  end

  describe "1. a node that halts twice" do
    # (minutes of TLC)
    @tag :slow
    @tag item: :two_halts
    test "nothing of the first two incarnations is held after the third is up", %{ebin: ebin} do
      r = halts("code", ebin, [])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [Fix.GroupTwoHaltsProps.expected()]
    end

    # Step 101's copy (replica.ex:1368, in `handle_info({:nodedown, node},
    # state)`): the members and registrations of the node that is gone
    # are not taken out of the tables. The law alone (no outcome, no
    # check by name) finds it.
    # (minutes of TLC)
    @tag :slow
    @tag item: :two_halts_mutant
    test "a copy that keeps the rows of a node that is gone: found by the law", _ctx do
      ebin =
        mutant(
          "mutant-nodedown-keeps-rows",
          "    {purged_reg, purged_pg} = Data.purge_node(name, shard, dead_node)\n",
          "    {purged_reg, purged_pg} = {[], []}\n"
        )

      law = Laws.holders_alive({Fix.GroupTwoHaltsProps, :holders}, a: :acl, b: :bcl3)
      r = halts("mutant_keeps_rows", ebin, checks: [], finally: [law], observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "GlaPlus.Laws.Distributed.holders_alive/4"
    end
  end

  ## 2. Journal repair and snapshot repair

  # snapshot.ex:4, `@max_frame_counter 18_446_744_073_709_551_615` (a
  # size only): 1_000_000, as in step 97's snapshot scenario (TLC has no
  # number that big). Both paths run on this copy; `more` is a change of
  # replica.ex on top of it (a mutant).
  defp snapshot_ebin(name \\ "frame-counter-million", more \\ nil) do
    Upstream.patched_ebin(:group, name, fn dir ->
      path = Path.join(dir, "lib/group/replica/snapshot.ex")
      source = File.read!(path)
      from = "@max_frame_counter 18_446_744_073_709_551_615"
      [_before, _after] = String.split(source, from)
      File.write!(path, String.replace(source, from, "@max_frame_counter 1_000_000"))

      if more do
        {from, to} = more
        path = Path.join(dir, "lib/group/replica.ex")
        source = File.read!(path)
        [_before, _after] = String.split(source, from)
        File.write!(path, String.replace(source, from, to))
      end
    end)
  end

  # Step 94's parted conflict: the left client parts the nodes at 1000,
  # registers "k" and joins "room"; the right one does the same at 2000;
  # the left one heals at 3000; both read at 4000 (the signal, the
  # claims, the owner) and the left one reads the counters. Each stream
  # has two records made while apart. With the default journal the peer
  # asks for them (its cursor of the stream went with `nodedown`) and
  # they are sent from the journal; with a journal of one record the
  # first is gone and a snapshot is sent.
  @left_repair [:trap, :quiet, :part, {:register, "k"}, {:join, "room"}, {:sleep, 2000}] ++
                 [:heal, :quiet, :signal, :claims, :read, :paths]
  @right_repair [:trap, {:sleep, 2000}, {:register, "k"}, {:join, "room"}, {:sleep, 2000}] ++
                  [:signal, :claims, :read]

  defp repair(name, ebin, path, opts \\ []) do
    shards = [{:pid, :lshard}, {:pid, :rshard}]
    props = Fix.GroupRepairPathsProps

    report(
      name,
      Check.run(
        Map.merge(
          %{
            name: "group_repair_#{name}",
            ebin: [ebin],
            files: @repair_files,
            modules: @modules,
            servers: [lshard: {Fix.GroupRepairShard, 1}, rshard: {Fix.GroupRepairShard, 2}],
            clients: [
              lcl:
                {Fix.GroupRepairPaths, :client,
                 [{:pid, :lshard}] ++ shards ++ [{:pid, :rcl}, @left_repair]},
              rcl:
                {Fix.GroupRepairPaths, :client,
                 [{:pid, :rshard}] ++ shards ++ [{:pid, :lcl}, @right_repair]}
            ],
            nodes: [left: [:lshard, :lcl], right: [:rshard, :rcl]],
            keep_alive: [:lcl, :rcl],
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupTwo.stubs())
              |> Map.merge(Fix.GroupPrune.stubs())
              |> Map.merge(Fix.GroupTwo.turns())
              |> Map.merge(Fix.GroupRepairPaths.stubs(path))
              |> Map.drop(Fix.GroupRestartSnapshot.unstub()),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            observe: {props, :answers},
            finally: [{props, :repaired_alike}],
            bounds: %{
              max_mailbox: 8,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: 1,
              max_stack: 32
            },
            # (the snapshot path took 1 098 s on a loaded machine)
            timeout: 2400,
            workers: 4,
            translate_timeout: 600
          },
          Map.new(opts)
        )
      )
    )
  end

  ## 3 and 4. A shard killed and started again, Data a process

  # Step 109: Data a GenServer of its own (registered :g_data) that owns
  # every table; the shards read the tables and call it. The tables have
  # no heir (Data's own, as on a node), so `ets_steps: :owner` adds no
  # step here; every use of a table by a shard is a step already
  # (`shared_ets`), and a kill can land between two writes of the shard.
  defp crash(name, ebin, opts) do
    {law, opts} = Keyword.pop(opts, :law)
    props = Fix.GroupAckCrashProps

    report(
      name,
      Check.run(
        Map.merge(
          %{
            name: "group_ack_#{name}",
            ebin: [ebin],
            files: @crash_files,
            modules: @modules,
            shared_ets: true,
            ets_steps: :owner,
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupIssue32.stubs(:inline))
              |> Map.drop(Fix.GroupRestart.start_up())
              |> Fix.GroupDataProc.stubs(),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            observe: {props, :answers},
            finally: [{props, :ended} | List.wrap(law)],
            bounds: %{
              max_mailbox: 12,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: 2,
              max_stack: 32,
              max_timer_fires: 8
            },
            # (item 4 with turns took 1 060 s on a loaded machine)
            timeout: 2000,
            workers: 4,
            translate_timeout: 600
          },
          Map.new(opts)
        )
      )
    )
  end

  # One node: Data, shard 0, a client and a killer. The client watches
  # the shard, tells the killer, registers "k" and then "j", waits for
  # the shard's end and starts one (as its supervisor does), and reads
  # who owns "k" and "j" when all is quiet. The killer kills the shard at
  # any moment after it was told: before, inside or after either request.
  @ack_steps [:quiet, :watch, :now, {:register, "k"}, {:register, "j"}, :restart, :quiet] ++
               [{:owners, ["k", "j"]}]

  defp acked_kept,
    do:
      Laws.live_owner_kept({Fix.GroupAckCrashProps, :acked}, {Fix.GroupAckCrashProps, :owner},
        nil: {:cl, :here}
      )

  defp one_node(name, ebin, opts) do
    crash(
      name,
      ebin,
      [
        servers: [
          gdata: {Fix.GroupDataServer, {1, 1}},
          gshard: {Fix.GroupAckShard, {1, {:pid, :gdata}}}
        ],
        clients: [
          cl: {Fix.GroupAckCrash, :client, [1, nil, {:pid, :kcl}, @ack_steps]},
          kcl: {Fix.GroupAckCrash, :killer, []}
        ],
        keep_alive: [:cl],
        expect_exit: [gshard: :killed],
        law: acked_kept()
      ] ++ opts
    )
  end

  describe "3. acknowledged registrations survive a shard crash" do
    @tag :slow
    @tag item: :ack
    test "the code as it is", %{ebin: ebin} do
      r = one_node("code", ebin, [])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      # five ends: a register answered with an exit can still be on the
      # node (the kill came after the write, before the answer), and one
      # answered :ok always is
      assert length(r.terminals) == 5
    end

    # data.ex:745, in `repair_primary_replica_rows/2` (a shard's start,
    # `Data.repair_shard_indexes/2`): every claim row is taken for one of
    # an inactive cluster and deleted. The rebuilt projection has no
    # claim for "k" and drops it.
    @tag :slow
    @tag item: :ack_mutant
    test "a copy whose start drops the claims: found", _ctx do
      ebin =
        mutant(
          "mutant-start-drops-claims",
          """
                    if active_local_cluster?(name, cluster) and
                         valid_claim_authority?(
          """,
          """
                    if false and
                         valid_claim_authority?(
          """,
          "lib/group/replica/data.ex"
        )

      r = one_node("mutant_drops_claims", ebin, observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "GlaPlus.Laws.Distributed.live_owner_kept/5"
    end
  end

  # Two nodes, one shard each, each with its Data, the right node started
  # 100 ms after the left (step 109's `one_after_the_other`). At 1000 the
  # left client kills its shard and starts one at once; it registers "k"
  # as soon as the new shard is there, while the new shard and the right
  # one find each other again (peer_connect, the "ready" answer, hellos).
  # At 3000 it reads who owns "k" on both nodes.
  #
  # (With a right client that registers "j" at 1000 too and reads at
  # 3000, the search did not end in the 1300 s TLC was given: 299 498
  # distinct states, 1 372 221 generated, depth 405, 15 309 on the queue
  # and growing. Not kept as a test; this is that scenario without the
  # right client.)
  @left_ready [:quiet, :watch, :kill, :restart, {:register, "k"}, {:sleep, 2000}] ++
                [{:owners, ["k"]}]

  defp visible_on_both,
    do:
      Laws.live_owner_kept({Fix.GroupAckCrashProps, :acked}, {Fix.GroupAckCrashProps, :owner},
        left: {:lcl, :here},
        right: {:lcl, :there}
      )

  defp two_nodes(name, ebin, opts) do
    crash(
      name,
      ebin,
      [
        servers: [
          ldata: {Fix.GroupDataServer, {1, 1, 0}},
          rdata: {Fix.GroupDataServer, {2, 1, 100}},
          lshard: {Fix.GroupAckShard, {1, {:pid, :ldata}, 0, 1, 1_000, 0}},
          rshard: {Fix.GroupAckShard, {2, {:pid, :rdata}, 0, 1, 1_000, 100}}
        ],
        clients: [lcl: {Fix.GroupAckCrash, :client, [1, {:pid, :rshard}, nil, @left_ready]}],
        nodes: [left: [:ldata, :lshard, :lcl], right: [:rdata, :rshard]],
        keep_alive: [:lcl],
        expect_exit: [lshard: :killed],
        law: visible_on_both()
      ] ++ opts
    )
  end

  describe "4. after a shard restart replication comes back" do
    @tag :slow
    @tag item: :ready
    test "the code as it is", %{ebin: ebin} do
      r = two_nodes("ready", ebin, [])
      assert r.kind == :pass and r.exhaustive, Check.format(r)

      assert r.terminals == [
               [lcl: {:ok, [{:register, "k", :ok}, {:owners, [{"k", :lcl}], [{"k", :lcl}]}]}]
             ]
    end

    # replica.ex:451, at the end of `init/1`: a shard that starts sends no
    # probe (`peer_connect`) to the nodes it is connected to. At the
    # first start the left shard had no node to probe and the right one
    # probed it, so nothing changes there; the shard started again is the
    # one that has to probe. Its retry is the anti-entropy turn's
    # `probe_replica_peers/1`, and the timer is held here. A line for a
    # line: the timer is held by its line.
    @tag item: :ready_mutant
    test "a copy whose new shard does not probe its peers: found", _ctx do
      r = two_nodes("ready_mutant", no_probe(), observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "GlaPlus.Laws.Distributed.live_owner_kept/5"
    end

    # The same copy with turns of the anti-entropy timer (1000 ms): the
    # turn's probe is the retry, and the registration is on the right
    # node after it. (The timers are started again where the budget
    # ends: not exhaustive.)
    @tag :slow
    @tag item: :ready_mutant_turns
    test "... and the turn's probe brings it back", _ctx do
      r =
        two_nodes("ready_mutant_turns", no_probe(),
          timer_budgets: %{"replica.ex:3599" => 4},
          observe: false
        )

      assert r.kind == :pass and not r.exhaustive, Check.format(r)
    end

    defp no_probe do
      mutant(
        "mutant-start-no-probe",
        "    for remote_node <- Node.list() do\n",
        "    for remote_node <- [] do\n"
      )
    end
  end

  describe "2. a peer repaired by its journal or by a snapshot" do
    # One outcome on each path, and the same one: the right client (the
    # later time) keeps "k" on both nodes, the left one was told it lost.
    # The counters say which path each shard took: {snapshots it
    # installed, journal runs it sent}.
    # (fifteen minutes of TLC)
    @tag :slow
    @tag item: :journal
    test "the journal path", _ctx do
      r = repair("journal", snapshot_ebin(), :journal)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [ends] = r.terminals
      assert Fix.GroupRepairPathsProps.without_paths(ends) == Fix.GroupRepairPathsProps.expected()
      assert {:ok, answers} = elem(ends, 0)
      assert List.last(answers) == {{0, 1}, {0, 1}}
    end

    @tag :slow
    @tag item: :snapshot
    test "the snapshot path", _ctx do
      r = repair("snapshot", snapshot_ebin(), :snapshot)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [ends] = r.terminals
      assert Fix.GroupRepairPathsProps.without_paths(ends) == Fix.GroupRepairPathsProps.expected()
      assert {:ok, answers} = elem(ends, 0)
      assert {{l_snapshots, 0}, {r_snapshots, 0}} = List.last(answers)
      assert l_snapshots >= 1 and r_snapshots >= 1
    end

    # replica.ex:6153, in `reconcile_registry_snapshot_batch_rows/6`: a
    # claim of the snapshot for a key that this shard projects already is
    # staged and not reconciled. Only the snapshot path goes there.
    @tag :slow
    @tag item: :snapshot_mutant
    test "a copy that does not reconcile a snapshot's contended claim: found", _ctx do
      ebin =
        snapshot_ebin(
          "frame-counter-million-mutant-snapshot-no-reconcile",
          {"""
                         {acc, events} =
                           reconcile_registry_projection(acc, cluster, key, :reconcile, [])
           """,
           """
                         {acc, events} = {acc, []}
           """}
        )

      r = repair("snapshot_mutant", ebin, :snapshot, observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupRepairPathsProps.repaired_alike/1"
    end

    # ... and the same copy on the journal path: the law holds, with the
    # outcome of the code (the change is on the snapshot path only).
    @tag :slow
    @tag item: :snapshot_mutant_journal
    test "... and not on the journal path", _ctx do
      ebin = snapshot_ebin("frame-counter-million-mutant-snapshot-no-reconcile")
      r = repair("snapshot_mutant_journal", ebin, :journal)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [ends] = r.terminals
      assert Fix.GroupRepairPathsProps.without_paths(ends) == Fix.GroupRepairPathsProps.expected()
    end
  end
end
