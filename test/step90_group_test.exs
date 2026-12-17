defmodule GlaPlus.Step90GroupTest do
  @moduledoc """
  phoenixframework/group (main of 2026-11-19, 054b6cc, after 0.3.2,
  unmodified): a process group and registry for a cluster, with TLA+
  models of its own in test/formal. The question was whether the code
  holds what those models and the README say. The checker reached one of
  its two large modules.

  Group in short. Each node has `Group.Replica.Data`, the process that
  owns every ETS table and is the only writer of what the node believes
  about its peers, and N shards, `Group.Replica`. A shard appends each
  local change to a journal (a stream per origin, generation, shard and
  cluster, with rising sequence numbers), applies it and sends it to the
  same shard of every peer; the receiver applies only the next record of
  a stream, asks again from its cursor after a gap, and gets a snapshot
  when the journal no longer has the record. Peers are known by a
  generation and a revision of their cluster epochs, told in hellos and
  heartbeats; a node that goes down, or is silent for the lease, loses
  all its rows on the others. A key registered on two nodes goes to the
  later registration, and each node ends its own loser.

  What is checked, all of it on `Group.Replica.Data` alone
  (test/fixtures/group_data.ex): one process runs Data's `init/1` and
  then Data's public functions and `handle_call/3`, and
  `GlaPlus.Model.choose/1` picks each next request.

  1. The membership counts (`pg_counts`) are the rows there are, after
     any three of: join, join again with other metadata, a batch that
     names one membership twice, leave, the peer's rows removed, the
     member dead. (README: "updated from the actual before/after
     membership diff".) Holds.

  2. The journal after any five appends, applies and prunes to two
     records, on two streams: nothing unapplied is pruned, the retained
     records have no gap, the repair for any cursor begins at the next
     record, and after a prune with nothing unapplied no more than two
     are kept. (GroupAntiEntropy.tla, BoundedJournal.) Holds.

  3. Remote authority after any four requests out of hello, heartbeat
     hint, incremental cluster control, control with a gap, a lane
     reading and later installing a view, lease end and nodedown, with
     generations 1 and 2 and revisions 0 to 2, so with every stale and
     reordered one: a lane is enabled only with the newest authority Data
     was told of, the installed authority never goes back, nothing is
     left of a retired peer. (AuthorityHint.tla:
     EnabledLaneMatchesExactAuthority, NoLaneWithoutExactAuthority,
     HintRequiresPriorExactAuthority, AppliedAuthorityRespectsItsFence.)
     Holds.

  Each of the three is found false for a copy of Data with one guard
  removed, and each search function also runs on the BEAM with real ETS
  and random choices (longer runs than the checker's), without a
  failure. No counterexample against the unmodified code was found.

  What the checker could not do, which is most of the question:

    * `:ets.update_counter/4` (data.ex:505, :2326, :2786),
      `delete_all_objects/1`, `safe_fixtable/2`, `next/2` and `prev/2`
      were not among its ETS functions; they are since step 93, and the
      searches run Data on them.

    * `Group.Replica` (6700 lines, one GenServer): one shard that owns
      the tables, one message a turn (`Fix.GroupPrune.in_order/0`), with
      snapshots, named clusters, generation changes, leases and start-up
      repair cut off (`Fix.GroupPrune.stubs/0`), is checked: a join and
      the read after it, 65 states, a module of 17 MB, 20 s in all. That
      took three changes to the checker (functions without steps written
      once; results bound by a LAMBDA, which TLC's parser can take where
      it ran out of 18 GB on a set binding a result; a stub for the
      `:erlang.system_time/0` that `System.system_time/0` is compiled
      to). Before them the module was 270 MB and was not read by TLC.
      Two shards, one on each of two nodes, are checked in step 94.

    * So nothing of the protocol between two shards was model-checked
      in this step (step 94 has two shards on two nodes: joins, leaves,
      deaths, a registry conflict, a partition and its heal; what it
      leaves out is said there):
      not delivery, gaps and repair, not acknowledgements and snapshots
      (ReplicaAck.tla, SnapshotAssembly.tla), not eviction on nodedown
      (PeerEviction.tla), not the registry conflict (which the repo's own
      models do not have either), not the turns in which a shard takes
      `nodedown`, hellos and `:DOWN` before frames that arrived earlier.
      `:net_kernel.monitor_nodes/1` and `:erlang.send_nosuspend/3` are
      not modelled in any case and would have been stubs.

  The last tests run the whole of Group on two real nodes: joins, a
  leave and a death arrive; a partition and its heal; the same key
  registered on both nodes, connected and parted. They pass. They are
  ordinary tests of a few schedules, not a search. Two of them record
  what the code does where a reader may expect otherwise: a loser of a
  registry conflict that traps exits stays alive (it is sent an exit
  signal, not killed) and is no longer registered; `Group.unregister/2`
  removes the key whichever process of the node calls it.

  A pass here is for Data's rows under requests in any order, in one
  process, within these bounds. It says nothing about `Group.Replica`.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_400_000
  @compile {:no_warn_undefined,
            [
              Fix.GroupData,
              Fix.GroupEts,
              Fix.GroupPeerRun,
              Fix.GroupPrune,
              Fix.GroupStub,
              Group.Replica.Data
            ]}

  @data_file "test/fixtures/group_data.ex"
  @data_modules [Group.Replica.Data, Group.Replica.WireProtocol]

  setup_all do
    ebin = Upstream.ebin(:group)
    Logger.configure(level: :none)
    Loader.compile_file(@data_file)
    {:ok, ebin: ebin}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP90_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  defp data(name, fun, args, ebin, opts \\ []) do
    report(
      name,
      Check.run(
        Map.merge(
          %{
            name: "group_#{name}",
            ebin: [ebin],
            files: [@data_file],
            modules: @data_modules,
            clients: [c1: {Fix.GroupData, fun, args}],
            stubs:
              Map.put(
                Fix.GroupEts.stubs(),
                {Group.Replica.WireProtocol, :new_generation, 0},
                {Fix.GroupData, :generation}
              ),
            bounds: %{max_mailbox: 1, min_int: -4, max_int: 1000},
            finally: [{Fix.GroupData, :never_wrong}],
            observe: {Fix.GroupData, :outcome},
            timeout: 900
          },
          Map.new(opts)
        )
      )
    )
  end

  # The same function on the BEAM, against the module the VM has loaded
  # (the pinned, unmodified one) and real ETS, taking the given choices.
  # (The process owns Data's named tables. The next run needs them gone,
  # which they are once the process has ended: its DOWN is waited for.)
  defp beam(fun, args, choices) do
    {pid, ref} =
      spawn_monitor(fn ->
        Process.put(:gla_choices, choices)
        exit({:result, apply(Fix.GroupData, fun, args)})
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:result, result}} -> result
      {:DOWN, ^ref, :process, ^pid, reason} -> exit(reason)
    end
  end

  # `runs` sequences of `steps` choices each, drawn with a fixed seed
  defp beam_random(fun, args, options, steps, runs) do
    :rand.seed(:exsss, {90, 90, 90})

    for _ <- 1..runs do
      choices = for _ <- 1..steps, do: Enum.random(options)
      {choices, beam(fun, args, choices)}
    end
    |> Enum.reject(fn {_choices, result} -> result == :ok end)
  end

  describe "Group.Replica.Data alone" do
    test "the membership counts are the rows, after any three changes", %{ebin: ebin} do
      r = data("counts", :counts, [3], ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{:ok, :ok}]

      # and on the BEAM, with real ETS: 2000 runs of 12 changes
      assert beam_random(:counts, [12], Fix.GroupData.count_ops(), 12, 2000) == []
    end

    test "the journal: bounded, without gaps, and a repair starts where it is asked to", %{
      ebin: ebin
    } do
      r = data("journal", :journal, [5, 2], ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{:ok, :ok}]

      assert beam_random(:journal, [14, 3], Fix.GroupData.journal_ops(), 14, 2000) == []
    end

    test "remote authority: a lane is enabled only with the newest authority", %{ebin: ebin} do
      r = data("authority", :authority, [4], ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{:ok, :ok}]

      assert beam_random(:authority, [16], Fix.GroupData.requests(), 16, 4000) == []
    end
  end

  # That these properties can fail: one guard of Data removed at a time
  # (copies of the checkout; the module this VM has loaded stays the
  # unmodified one).
  describe "mutants of Group.Replica.Data" do
    test "a batch that names a membership twice counts it twice: found" do
      ebin =
        Upstream.group_data_mutant_ebin(
          "mutant-count-twice",
          "            Map.put(transitions, member, {initial, entry})\n",
          "            Map.put(transitions, member, {nil, entry})\n"
        )

      r = data("mutant_counts", :counts, [3], ebin, allow_crash: true)
      assert r.kind == :counterexample, Check.format(r)
    end

    test "a prune that does not move the floor: a repair starts at the wrong record: found" do
      ebin =
        Upstream.group_data_mutant_ebin(
          "mutant-floor",
          "{stream_id, head, max(floor, seq + 1), local_applied}",
          "{stream_id, head, floor, local_applied}"
        )

      r = data("mutant_journal", :journal, [5, 2], ebin)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupData.never_wrong/1"
    end

    test "a stale hello is installed: the authority goes back: found" do
      ebin =
        Upstream.group_data_mutant_ebin(
          "mutant-stale-hello",
          "    if stale? do\n      {:reply, :stale, state}",
          "    if false and stale? do\n      {:reply, :stale, state}"
        )

      r = data("mutant_authority", :authority, [4], ebin)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupData.never_wrong/1"
    end
  end

  # Group.Replica itself. One shard (the tables are its own:
  # Fix.GroupShard), one client that joins a group and reads it back;
  # everything a default-cluster run without a pruned journal does not
  # use is cut off (Fix.GroupPrune).
  describe "one shard of Group.Replica" do
    test "a join on one shard and the read after it", %{ebin: ebin} do
      Loader.compile_file("test/fixtures/group_run.ex")

      r =
        report(
          "shard",
          Check.run(%{
            name: "group_shard",
            ebin: [ebin],
            files: [@data_file, "test/fixtures/group_run.ex"],
            modules: [
              Group,
              Group.Replica,
              Group.Replica.Data,
              Group.Replica.WireProtocol,
              Group.Replica.Snapshot,
              Group.Transport.DistErl,
              Group.Transport,
              Group.Event
            ],
            servers: [lshard: {Fix.GroupShard, 1}],
            clients: [cl: {Fix.GroupRun, :solo, [{:pid, :lshard}]}],
            keep_alive: [:cl],
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupStub.stubs())
              |> Map.merge(Fix.GroupPrune.stubs())
              |> Map.merge(Fix.GroupPrune.in_order()),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            props: "scenarios/results_props.tla",
            observe: true,
            bounds: %{max_mailbox: 4, min_int: -10_000_000, max_int: 10_000_000, max_spawns: 1},
            timeout: 600,
            translate_timeout: 240
          })
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      # the reader sees itself as the only member, in every run
      assert [obs] = r.terminals
      assert ["ok", v] = GlaPlus.TLC.Value.get(obs, {:mv, "cl"})
      assert GlaPlus.TLC.Value.to_elixir(v) == true
      assert r.stats.code_bytes < 40_000_000
    end
  end

  # The whole of Group, unmodified, on two `:peer` nodes: what could not
  # be given to the checker (see the @moduledoc), as plain tests.
  describe "on two real nodes" do
    setup %{ebin: ebin} do
      dir = Path.join(System.tmp_dir!(), "gla_group_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      Code.put_compiler_option(:ignore_module_conflict, true)

      for {mod, bin} <- Code.compile_file("test/fixtures/group_peer_run.ex"),
          do: File.write!(Path.join(dir, "#{mod}.beam"), bin)

      paths = Enum.flat_map([dir, ebin | :code.get_path()], &[~c"-pa", to_charlist(&1)])
      id = System.unique_integer([:positive])

      nodes =
        for side <- [:left, :right] do
          {:ok, peer, node} =
            :peer.start(%{
              name: :"gla_group_#{side}#{id}",
              host: ~c"127.0.0.1",
              longnames: true,
              connection: :standard_io,
              args: paths ++ GlaPlus.NodeRestarts.dist_args() ++ no_auto_connect()
            })

          {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
          {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:logger])
          :ok = :peer.call(peer, Logger, :configure, [[level: :none]])
          {peer, node}
        end

      on_exit(fn ->
        for {peer, _} <- nodes do
          try do
            :peer.stop(peer)
          catch
            _, _ -> :ok
          end
        end

        File.rm_rf!(dir)
      end)

      [{pl, _nl}, {pr, nr}] = nodes
      # a short anti-entropy interval and lease, so that repairs are seen
      opts = [replicated_anti_entropy_interval: 100, replicated_peer_lease_timeout: 2_000]
      :ok = on(pl, :start, [opts])
      :ok = on(pr, :start, [opts])
      true = :peer.call(pl, Node, :connect, [nr])
      {:ok, pl: pl, pr: pr, nr: nr}
    end

    defp on(peer, fun, args), do: :peer.call(peer, Fix.GroupPeerRun, fun, args)

    # A link between the nodes is made by `Node.connect/1` only, so that
    # two nodes a test has parted stay parted until the test connects
    # them. Without this the kernel can make the link again by itself:
    # at nodeup `:global` begins a handshake of its own, and its locker
    # process, when the link goes before that is over, calls
    # `global_name_server` of the other node (`set_lock` or `del_lock`,
    # a `gen_server:multi_call/3`, whose monitor connects). Seen under
    # load with these tests' steps, about 1 run in 25: `auto_connect`
    # right after the locker's call, the nodes linked again within
    # milliseconds of the `nodedown`, and then the left registration on
    # the right node, whose own was refused (`{:error, :taken}`). Group
    # sends with `:noconnect` and had no part in it.
    defp no_auto_connect, do: [~c"-kernel", ~c"dist_auto_connect", ~c"never"]

    # both nodes answer `expected` (replication is asynchronous)
    defp both(pl, pr, fun, args, expected, tries \\ 200) do
      answers = {on(pl, fun, args), on(pr, fun, args)}

      cond do
        answers == {expected, expected} -> :ok
        tries == 0 -> flunk("#{fun}: #{inspect(answers)}, expected #{inspect(expected)} on both")
        true -> Process.sleep(25) && both(pl, pr, fun, args, expected, tries - 1)
      end
    end

    defp eventually(fun, tries \\ 200) do
      cond do
        fun.() -> :ok
        tries == 0 -> flunk("the nodes did not get there")
        true -> Process.sleep(25) && eventually(fun, tries - 1)
      end
    end

    test "joins, a leave and a death reach the other node", %{pl: pl, pr: pr} do
      assert on(pl, :member, [:la, [{:join, "room"}]]) == [:ok]
      assert on(pr, :member, [:ra, [{:join, "room"}]]) == [:ok]
      assert on(pr, :member, [:rb, [{:join, "room"}]]) == [:ok]
      both(pl, pr, :members, ["room"], [:la, :ra, :rb])
      both(pl, pr, :count, ["room"], 3)

      assert on(pr, :tell, [:rb, {:leave, "room"}]) == :ok
      both(pl, pr, :members, ["room"], [:la, :ra])

      true = on(pl, :kill, [:la])
      both(pl, pr, :members, ["room"], [:ra])
      both(pl, pr, :count, ["room"], 1)
    end

    test "a partition: each side lists its own members; healed: both list all", ctx do
      %{pl: pl, pr: pr, nr: nr} = ctx
      assert on(pl, :member, [:la, [{:join, "room"}]]) == [:ok]
      assert on(pr, :member, [:ra, [{:join, "room"}]]) == [:ok]
      both(pl, pr, :members, ["room"], [:la, :ra])

      true = :peer.call(pl, Node, :disconnect, [nr])
      eventually(fn -> on(pl, :members, ["room"]) == [:la] end)
      eventually(fn -> on(pr, :members, ["room"]) == [:ra] end)

      # while parted: a join on the left, a death and a join on the right
      assert on(pl, :member, [:lb, [{:join, "room"}]]) == [:ok]
      true = on(pr, :kill, [:ra])
      assert on(pr, :member, [:rc, [{:join, "room"}]]) == [:ok]

      true = :peer.call(pl, Node, :connect, [nr])
      both(pl, pr, :members, ["room"], [:la, :lb, :rc])
    end

    test "the same key registered on both nodes at once: one owner, the other is ended", ctx do
      %{pl: pl, pr: pr} = ctx
      left = Task.async(fn -> on(pl, :member, [:la, [{:register, "k"}]]) end)
      right = Task.async(fn -> on(pr, :member, [:ra, [{:register, "k"}]]) end)
      answers = {Task.await(left), Task.await(right)}
      # (the second one is refused when the first has already arrived)
      assert answers in [{[:ok], [:ok]}, {[:ok], [error: :taken]}, {[error: :taken], [:ok]}]

      eventually(fn ->
        owner = on(pl, :registered, ["k"])
        owner != nil and owner == on(pr, :registered, ["k"])
      end)

      owner = on(pl, :registered, ["k"])

      if answers == {[:ok], [:ok]} do
        {loser_node, loser} = if owner == :la, do: {pr, :ra}, else: {pl, :la}
        eventually(fn -> not on(loser_node, :alive?, [loser]) end)
        # and it stays that way
        Process.sleep(300)
        both(pl, pr, :registered, ["k"], owner)
      end
    end

    test "registered on both sides of a partition: one owner after the heal", ctx do
      %{pl: pl, pr: pr, nr: nr} = ctx
      true = :peer.call(pl, Node, :disconnect, [nr])
      eventually(fn -> :peer.call(pr, Node, :list, []) == [] end)
      assert on(pl, :member, [:la, [{:register, "k"}]]) == [:ok]
      right = on(pr, :member, [:ra, [{:register, "k"}]])

      # (refused once on a loaded machine, when the nodes could link
      # again by themselves: see `no_auto_connect/0`. Should it be
      # refused again, say what the nodes list.)
      assert right == [:ok],
             "the right side got #{inspect(right)}; nodes it lists: " <>
               "#{inspect(:peer.call(pr, Node, :list, []))}, the left: #{inspect(:peer.call(pl, Node, :list, []))}"

      assert {on(pl, :registered, ["k"]), on(pr, :registered, ["k"])} == {:la, :ra}

      true = :peer.call(pl, Node, :connect, [nr])

      eventually(fn ->
        owner = on(pl, :registered, ["k"])
        owner != nil and owner == on(pr, :registered, ["k"])
      end)

      owner = on(pl, :registered, ["k"])
      {loser_node, loser} = if owner == :la, do: {pr, :ra}, else: {pl, :la}
      owner_node = if owner == :la, do: pl, else: pr
      eventually(fn -> not on(loser_node, :alive?, [loser]) end)
      assert on(owner_node, :alive?, [owner])
      Process.sleep(300)
      both(pl, pr, :registered, ["k"], owner)
    end

    # Two things the code does that a reader of "the losing process is
    # terminated" and of `unregister/2` may not expect. Both are what the
    # code says; neither is a fault of the replication.
    test "a loser that traps exits stays alive, and is no longer registered", ctx do
      %{pl: pl, pr: pr, nr: nr} = ctx
      true = :peer.call(pl, Node, :disconnect, [nr])
      eventually(fn -> :peer.call(pr, Node, :list, []) == [] end)
      assert on(pl, :member, [:la, [:trap_exits, {:register, "k"}]]) == [false, :ok]
      assert on(pr, :member, [:ra, [:trap_exits, {:register, "k"}]]) == [false, :ok]
      true = :peer.call(pl, Node, :connect, [nr])

      eventually(fn ->
        owner = on(pl, :registered, ["k"])
        owner != nil and owner == on(pr, :registered, ["k"])
      end)

      owner = on(pl, :registered, ["k"])
      {loser_node, loser} = if owner == :la, do: {pr, :ra}, else: {pl, :la}
      eventually(fn -> on(loser_node, :exit_signal, [loser]) != nil end)

      assert {:group_registry_conflict, "k", %{tag: ^owner}} =
               on(loser_node, :exit_signal, [loser])

      assert on(loser_node, :alive?, [loser])
      both(pl, pr, :registered, ["k"], owner)
    end

    test "any process of the node can unregister a key another process registered", ctx do
      %{pl: pl, pr: pr} = ctx
      assert on(pl, :member, [:la, [{:register, "k"}]]) == [:ok]
      both(pl, pr, :registered, ["k"], :la)
      assert on(pl, :member, [:lb, [{:unregister, "k"}]]) == [:ok]
      both(pl, pr, :registered, ["k"], nil)
      assert on(pl, :alive?, [:la])
    end
  end
end
