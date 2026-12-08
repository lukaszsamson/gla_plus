defmodule GlaPlus.Step109GroupDataProcessTest do
  @moduledoc """
  phoenixframework/group (054b6cc, unmodified) with `Group.Replica.Data`
  as a process of its own, as it is on a node: a GenServer registered as
  `:g_data` that owns every table (`shared_ets: true`), with the shards
  reading the tables and asking it with `GenServer.call/3`. Until here
  a shard did Data's requests itself (step 90's stub of
  `GenServer.call/3`) and owned the tables, which is why step 104 had
  to write a step into a fixture for issue 32 and a row for issue 33.

  What is in the model that was not: Data's `init/1` and `handle_call/3`
  run in Data's process; a request of a shard is a call and an answer,
  and the shard can be killed while Data does the request; every use of
  a table is a step, so a shard, Data and a client of one node take
  turns between two reads; the tables outlive a shard; a node can have
  two shards that share Data's tables.

  What is replaced: the stub sets of steps 94, 97 and 104 without the
  stub of `GenServer.call/3`. Fix.GroupDataServer is `Data.init/1` and
  `Data.handle_call/3` with the registration of the name before
  (`Data.start_link/1`'s `name:`), and it puts the configuration, which
  Group's supervisor does. Fix.GroupProcShard is `Group.Replica.init/1`
  after the registration of the shard's name and a first call to Data
  that waits for Data's `init/1` (a supervisor starts Data first).
  Nothing was unsupported: the translation of Data as a server and of
  the shards with tables they do not own needed no change of the
  checker.

  ## One shard a node

    * Step 94's join (a join on the left is read on the right) with all
      four servers started at the same moment, and with the right node
      started after the left one.
    * Issue 32 (step 104 has what it says). No kill: one outcome. The
      left shard killed by another process at any moment after the
      right node's connect has answered, and started again as its
      supervisor does (the tables are Data's and stay): the law "both
      have the member, both route "blue" to both nodes" is false. In
      TLC's run the left shard takes the `replica_cluster_open`, calls
      Data with `put_remote_cluster_epochs`, and is killed while Data
      does the request; Data finishes it and answers nobody;
      `add_cluster_node` is never asked. The new shard finds the peer's
      revision exact. At the end the left node has the member and
      routes "blue" to itself, the right one routes to both and has no
      member: the issue's outcome and step 104's, with no step written
      for it and no option.

  ## Two shards a node (issue 33)

  Two nodes with two shards each, started one after the other
  (`delay`), the left node first: a supervisor starts its children in
  order, and the nodes are started apart to keep the start out of the
  search (see "Numbers" for what the start costs). The left shard 0 has
  an anti-entropy timer of 1000 ms; the other three have none within
  the scenario and send no heartbeat. `Group.get_config/1` is replaced
  for that (each shard has the interval it was started with) and
  `System.monotonic_time/1` is what a shard was told, as in step 104.

  The sequence is the one of step 104's real nodes: the right client's
  member joins; the left shard 0 is told a time beyond the lease and
  takes no message for a while (`:sys.suspend/1` there, a sleep in a
  callback here); its timer fires; the left client calls what
  `Group.connect/2` calls (Data has the new revision and has sent the
  shard its `cluster_connect`, which waits behind the timer's message);
  the shard goes on. Nothing of a second shard is written by a fixture:
  the row of lane 1 is the one the left shard 1 wrote when it found the
  right shard 1.

  ## Numbers

  See docs/STEP41.md, "Step 109".
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_400_000
  @compile {:no_warn_undefined,
            [
              Fix.GroupEts,
              Fix.GroupPrune,
              Fix.GroupTwo,
              Fix.GroupTwoProps,
              Fix.GroupRestart,
              Fix.GroupIssue32,
              Fix.GroupIssue32Props,
              Fix.GroupIssue33,
              Fix.GroupIssue33Props,
              Fix.GroupDataProcProps,
              Fix.GroupDataProc,
              Fix.GroupDataServer,
              Fix.GroupProcShard
            ]}

  @files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_restart.ex",
    "test/fixtures/group_issue32.ex",
    "test/fixtures/group_issue33.ex",
    "test/fixtures/group_data_proc.ex"
  ]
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

  setup_all do
    ebin = Upstream.ebin(:group)
    Logger.configure(level: :none)
    Enum.each(@files, &Loader.compile_file/1)
    {:ok, ebin: ebin}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP109_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  defp base(name, ebin, opts) do
    Map.merge(
      %{
        name: "group_data_proc_#{name}",
        ebin: [ebin],
        files: @files,
        modules: @modules,
        shared_ets: true,
        timer_budgets: %{"replica.ex:3599" => 0},
        clock: :quiet,
        bounds: %{max_mailbox: 8, min_int: -10_000_000, max_int: 10_000_000, max_spawns: 1},
        timeout: 1300,
        workers: 4,
        translate_timeout: 600
      },
      Map.new(opts)
    )
  end

  # Step 94's two shards, one on each node, each with the Data process
  # of its node. Clients :lcl and :rcl of Fix.GroupTwo.client/5.
  defp two(name, ebin, left_steps, right_steps, opts) do
    {law, opts} = Keyword.pop(opts, :law)
    shards = [{:pid, :lshard}, {:pid, :rshard}]

    clients =
      [
        lcl:
          left_steps &&
            {Fix.GroupTwo, :client,
             [{:pid, :lshard}] ++ shards ++ [right_steps && {:pid, :rcl}, left_steps]},
        rcl:
          right_steps &&
            {Fix.GroupTwo, :client,
             [{:pid, :rshard}] ++ shards ++ [left_steps && {:pid, :lcl}, right_steps]}
      ]
      |> Enum.filter(&elem(&1, 1))

    report(
      name,
      Check.run(
        base(
          name,
          ebin,
          [
            servers: [
              ldata: {Fix.GroupDataServer, {1, 1}},
              rdata: {Fix.GroupDataServer, {2, 1}},
              lshard: {Fix.GroupProcShard, {1, {:pid, :ldata}}},
              rshard: {Fix.GroupProcShard, {2, {:pid, :rdata}}}
            ],
            clients: clients,
            nodes: [
              left: [:ldata, :lshard] ++ if(left_steps, do: [:lcl], else: []),
              right: [:rdata, :rshard] ++ if(right_steps, do: [:rcl], else: [])
            ],
            keep_alive: Keyword.keys(clients),
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupTwo.stubs())
              |> Map.merge(Fix.GroupPrune.stubs())
              |> Map.merge(Fix.GroupTwo.turns())
              |> Fix.GroupDataProc.stubs(),
            observe: {Fix.GroupTwoProps, :answers},
            finally: if(law, do: [{Fix.GroupTwoProps, law}], else: [])
          ] ++ opts
        )
      )
    )
  end

  describe "two shards, each with the Data process of its node" do
    test "a join on the left is read on the right", %{ebin: ebin} do
      r = two("join", ebin, [:quiet, {:join, "room"}, :quiet, :read], nil, law: :join)
      assert r.kind == :pass, Check.format(r)
      assert r.terminals == [{{:ok, [:ok, {{[:l], nil}, {[:l], nil}}]}, nil}]
    end

    # the right node starts when the left one has started
    test "the same with the nodes started one after the other", %{ebin: ebin} do
      r =
        two("join_staggered", ebin, [:quiet, {:join, "room"}, :quiet, :read], nil,
          law: :join,
          servers: one_after_the_other()
        )

      assert r.kind == :pass, Check.format(r)
      assert r.terminals == [{{:ok, [:ok, {{[:l], nil}, {[:l], nil}}]}, nil}]
    end
  end

  # one shard a node, all started at the same moment
  defp together do
    [
      ldata: {Fix.GroupDataServer, {1, 1}},
      rdata: {Fix.GroupDataServer, {2, 1}},
      lshard: {Fix.GroupProcShard, {1, {:pid, :ldata}}},
      rshard: {Fix.GroupProcShard, {2, {:pid, :rdata}}}
    ]
  end

  # one shard a node; the right node's processes start 100 ms later
  defp one_after_the_other do
    [
      ldata: {Fix.GroupDataServer, {1, 1, 0}},
      rdata: {Fix.GroupDataServer, {2, 1, 100}},
      lshard: {Fix.GroupProcShard, {1, {:pid, :ldata}, 0, 1, 1_000, 0}},
      rshard: {Fix.GroupProcShard, {2, {:pid, :rdata}, 0, 1, 1_000, 100}}
    ]
  end

  # Issue 32 (step 104 has what it says): clients :lcl and :rcl of
  # Fix.GroupDataProc.client/5. With `kill: true` a process of the left
  # node kills shard 0 of its node at any moment after a client's :now.
  defp run32(name, ebin, left_steps, right_steps, opts) do
    {kill, opts} = Keyword.pop(opts, :kill, false)
    {law, opts} = Keyword.pop(opts, :law)
    shards = [{:pid, :lshard}, {:pid, :rshard}]
    killer = if(kill, do: {:pid, :kcl})

    clients =
      [
        lcl: {Fix.GroupDataProc, :client, [:left] ++ shards ++ [left_steps, killer]},
        rcl: {Fix.GroupDataProc, :client, [:right] ++ shards ++ [right_steps, killer]}
      ] ++ if(kill, do: [kcl: {Fix.GroupDataProc, :killer, []}], else: [])

    report(
      name,
      Check.run(
        base(
          "issue32_" <> name,
          ebin,
          [
            servers: one_after_the_other(),
            clients: clients,
            nodes: [
              left: [:ldata, :lshard, :lcl] ++ if(kill, do: [:kcl], else: []),
              right: [:rdata, :rshard, :rcl]
            ],
            keep_alive: [:lcl, :rcl],
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupIssue32.stubs(:inline))
              |> Map.drop(Fix.GroupRestart.start_up())
              |> Fix.GroupDataProc.stubs(),
            observe: {Fix.GroupIssue32Props, :answers},
            finally: if(law, do: [{Fix.GroupIssue32Props, law}], else: []),
            bounds: %{
              max_mailbox: 24,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: 2,
              max_timer_fires: 8
            }
          ] ++ opts
        )
      )
    )
  end

  describe "issue 32" do
    # the left node connects "blue" at 1000, the right one at 2000; the
    # left client joins "room" in "blue" at 3000 and reads at 4000
    @left32 [:quiet, :watch, {:connect, "blue"}, :restart, :quiet] ++
              [{:join, "blue", "room"}, :quiet, :read]
    @right32 [{:sleep, 2000}, {:connect, "blue"}]

    test "no kill: the join is read on the peer", %{ebin: ebin} do
      left = [:quiet, {:connect, "blue"}, {:sleep, 2000}, {:join, "blue", "room"}, :quiet, :read]
      r = run32("no_kill", ebin, left, @right32, law: :read_on_the_peer)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert length(r.terminals) == 1
    end

    # the same with all four servers started at the same moment
    @tag :slow
    test "no kill, the nodes started together", %{ebin: ebin} do
      left = [:quiet, {:connect, "blue"}, {:sleep, 2000}, {:join, "blue", "room"}, :quiet, :read]

      r =
        run32("no_kill_together", ebin, left, @right32,
          law: :read_on_the_peer,
          servers: together()
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert length(r.terminals) == 1
    end

    # The left shard is killed by another process at any moment after the
    # right client's connect has answered. Nothing says where a step
    # ends: a request to Data is a `GenServer.call/3` to the process that
    # owns the tables, and the shard that waits for its answer can be
    # killed there, as on a node.
    @tag :slow
    test "killed at any moment while it takes the peer's connect: found", %{ebin: ebin} do
      r =
        run32("kill", ebin, @left32, @right32 ++ [:now],
          kill: true,
          expect_exit: [lshard: :killed],
          law: :read_on_the_peer,
          observe: false
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupIssue32Props.read_on_the_peer/1"
    end
  end

  # Issue 33: two shards on each node, started one after the other, the
  # left node first (`delay`). The anti-entropy timer of the left shard 0
  # is 1000 ms and may fire `turns` times; the other three have a timer
  # beyond the end of the scenario and send no heartbeat. `shards: 1`:
  # the same with one shard a node.
  defp run33(name, ebin, left_steps, right_steps, opts) do
    {law, opts} = Keyword.pop(opts, :law)
    {turns, opts} = Keyword.pop(opts, :turns, 2)
    {n, opts} = Keyword.pop(opts, :shards, 2)
    zero = [{:pid, :lshard}, {:pid, :rshard}]
    never = 1_000_000

    report(
      name,
      Check.run(
        base(
          "issue33_" <> name,
          ebin,
          [
            servers:
              [
                ldata: {Fix.GroupDataServer, {1, n, 0}},
                rdata: {Fix.GroupDataServer, {2, n, 30}},
                lshard: {Fix.GroupProcShard, {1, {:pid, :ldata}, 0, n, 1_000, 0}},
                rshard: {Fix.GroupProcShard, {2, {:pid, :rdata}, 0, n, never, 30}}
              ] ++
                if(n == 2,
                  do: [
                    lshardb: {Fix.GroupProcShard, {1, {:pid, :ldata}, 1, n, never, 10}},
                    rshardb: {Fix.GroupProcShard, {2, {:pid, :rdata}, 1, n, never, 40}}
                  ],
                  else: []
                ),
            clients: [
              lcl: {Fix.GroupDataProc, :client, [:left] ++ zero ++ [left_steps, nil]},
              rcl: {Fix.GroupDataProc, :client, [:right] ++ zero ++ [right_steps, nil]}
            ],
            nodes: [
              left: [:ldata, :lshard, :lcl] ++ if(n == 2, do: [:lshardb], else: []),
              right: [:rdata, :rshard, :rcl] ++ if(n == 2, do: [:rshardb], else: [])
            ],
            keep_alive: [:lcl, :rcl],
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupIssue33.stubs())
              |> Fix.GroupDataProc.stubs()
              |> Fix.GroupDataProc.two_shards(),
            timer_budgets: %{"replica.ex:3599" => turns},
            observe: {Fix.GroupIssue33Props, :answers},
            finally:
              case law do
                nil -> []
                {_, _} = mf -> [mf]
                name -> [{Fix.GroupIssue33Props, name}]
              end,
            bounds: %{
              max_mailbox: 12,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: 2,
              max_timer_fires: 12
            }
          ] ++ opts
        )
      )
    )
  end

  describe "issue 33" do
    # The right client's member joins at 100. At 500 the left shard 0 is
    # told the time 20 s (the lease is 15 s) and takes no message until
    # 1200 (`:sys.suspend/1` on the real nodes of step 104). Its
    # anti-entropy timer fires at 1000. At 1100 the left client connects
    # "blue": Data has the new revision and has sent the shard its
    # `cluster_connect`, behind the timer's message. Read at 2700 and
    # 2800.
    @right33 [{:sleep, 100}, {:join, "room"}, {:sleep, 2700}, :room]
    @held [{:sleep, 500}, {:clock, 20_000}, {:hold, 700}, {:sleep, 600}]
    @left33 @held ++ [{:connect, "blue"}, {:sleep, 1500}, :discovery]

    @tag :slow
    @tag timeout: 5_800_000
    test "two shards, the lease ends between the two halves of a connect", %{ebin: ebin} do
      r = run33("two_shards", ebin, @left33, @right33, law: :head_recovered, timeout: 5400)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupIssue33Props.head_recovered/1"
    end

    # The same sequence with the shard 1 of each node taking no message
    # from 400 (the right one) and 500 (the left one) until after the
    # reads: suspended, as shard 0 is for a while. Both have found each
    # other by then, and the row of lane 1 is theirs. What they would do
    # beside the shards 0 is not in this search.
    @right33_held [{:sleep, 100}, {:join, "room"}, {:sleep, 300}, {:hold_b, 9_000}] ++
                    [{:sleep, 2400}, :room]
    @left33_held [{:sleep, 500}, {:hold_b, 9_000}, {:clock, 20_000}, {:hold, 700}] ++
                   [{:sleep, 600}, {:connect, "blue"}, {:sleep, 1500}, :discovery]

    @tag :slow
    test "two shards, the shards 1 held: the member stays away", %{ebin: ebin} do
      r = run33("two_shards_b_held", ebin, @left33_held, @right33_held, law: :head_recovered)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupIssue33Props.head_recovered/1"
    end

    # The control of the one before: the shards 1 held, the lease ends
    # and nobody connects. The member is back with the next probe, so
    # the held shards are not what keeps it away.
    @left33_expiry [{:sleep, 500}, {:hold_b, 9_000}, {:clock, 20_000}, {:hold, 700}] ++
                     [{:sleep, 2100}, :discovery]

    @tag :slow
    test "two shards, the shards 1 held, the lease ends: the member is back", %{ebin: ebin} do
      law = {Fix.GroupDataProcProps, :back_after_expiry}
      r = run33("two_shards_b_held_expiry", ebin, @left33_expiry, @right33_held, law: law)
      assert r.kind == :pass, Check.format(r)
    end

    @tag :slow
    test "one shard, the same sequence: the member is back", %{ebin: ebin} do
      r = run33("one_shard", ebin, @left33, @right33, law: :head_recovered, shards: 1)
      assert r.kind == :pass, Check.format(r)
    end
  end
end
