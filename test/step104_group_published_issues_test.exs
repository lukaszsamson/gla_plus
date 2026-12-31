defmodule GlaPlus.Step104GroupPublishedIssuesTest do
  @moduledoc """
  phoenixframework/group (054b6cc, unmodified): two faults that other
  people found and published, as a test of the checker. Until here the
  checker was judged by what it found itself and by copies with one
  change written for it.

    * https://github.com/phoenixframework/group/issues/32
    * https://github.com/phoenixframework/group/issues/33

  Both were found by deterministic simulation with another tool, on
  main at 08b5a5d. Neither is closed, and the code they are about is
  the same at 054b6cc (`git diff 08b5a5d 054b6cc -- lib/group/replica.ex`
  does not touch the clauses for `replica_cluster_open`, `peer_connect`
  or `peer_connect_ack`), so the checkout of the other steps is used.

  ## Issue 32

  What it says: shard 0 takes a peer's `replica_cluster_open` (the peer
  has connected a named cluster) with two requests to
  `Group.Replica.Data`: `put_remote_cluster_epochs`, which records the
  peer's epochs and revision, and `add_cluster_node`, which adds the
  peer to the nodes the cluster is sent to (replica.ex:789 and 804). A
  shard that is killed between them leaves the tables, which are
  Data's, with the first and not the second. The shard its supervisor
  starts finds the peer's revision exact, asks for nothing, and does
  not send the cluster's records to the peer.

  The scenario: two nodes, a shard on each (step 97's, with the tables'
  heir, and what a named cluster needs of the code itself:
  `accepted_replica_cluster_epochs/4`, `do_cluster_connect/4`,
  `purge_superseded_remote_streams/3`). The left node connects "blue",
  then the right one; the left shard is killed while it takes the right
  one's `replica_cluster_open`; the left client starts a shard with the
  tables (step 97's :again), joins "room" in "blue" and reads both
  shards. The law: both have the member, and both route "blue" to both
  nodes.

  What decided whether the model has it: a request to Data is a
  `GenServer.call/3`, which step 90 replaced by the request done in the
  calling process (the shard owns the tables in a scenario). An ETS
  operation of a table's owner is no step, so both requests and
  everything up to the shard's next send were one step, and a kill
  could not come between them. With that stub the scenario passes (the
  control below). Here the answer of Data is a step of its own
  (Fix.GroupIssue32.data_call_then_a_step/3): a shard can be killed
  between two requests to Data, which is where a shard that waits for
  Data's answer is killed on a node. No kernel change. Nothing else hid
  it: no ETS function is replaced since step 93, and the stubs of the
  named clusters raise when reached, so a pass could not have been one
  that skipped them.

    * No kill: one outcome, the law's.
    * Killed at any moment after the right client's connect has
      answered: the law is false. In TLC's run the killer's signal is
      sent, the left shard takes the `replica_cluster_open`, has Data's
      answer to `put_remote_cluster_epochs`, and is dead. The new shard
      probes, the right shard sends its hello with revision 1 and the
      epoch of "blue", which the new shard takes as what it has
      already; the join is answered :ok; the left shard has the member
      and routes "blue" to `[:left]`, the right one has no member and
      routes to both.
    * The same with the requests as step 97 has them (one step): the
      law holds in every run. This is the control, and it is what the
      scenarios of steps 94 to 101 could see of such a kill.
    * The first search with a law that allows the issue's outcome
      beside the law's: see "Numbers".

  Not done in the model: anti-entropy turns after the restart (the
  real nodes had three, and the source says why they repair nothing:
  heads go to the nodes of `Data.cluster_nodes/2`, replica.ex:4111).
  A scenario in which the shard waits at exactly that request and is
  killed there, what the copy on the real nodes does, did not end in
  20 minutes on a busy machine and was dropped.

  Two real nodes with Group under its own supervisors, in a copy that
  stops shard 0 once between the two requests and has it killed there:
  after the restart the left node's `Group.nodes(:g, "blue")` is its
  own node only, a join on the left node is not on the right one and
  stays away over three anti-entropy turns, and a join on the right
  node is on both. The same observable as the model's. (A first copy
  with `Process.exit(self(), :kill)` at that place showed nothing: the
  shard went on into the second request before it ended.)

  ## Issue 33

  What it says, with three nodes and several shards: shard 0 of b
  misses c's heartbeats, its lease of c ends, it purges what it has of
  c and probes with a new epoch N. A `Group.connect/2` on b has just
  made a new revision, and the shard's anti-entropy turn comes before
  its `cluster_connect` request: the probe carries the new revision,
  c's shard does not have it yet and answers "not ready" (and sends no
  heads); the `replica_cluster_open` behind the probe makes it ready;
  the probe is repeated with the same epoch, c's shard answers "ready"
  to a duplicate, and sends no heads. b has nothing of c's stream until
  c writes to it again.

  Two nodes are enough. One shard a node is not: with one shard the
  lane whose lease ends is the node's last,
  `Data.expire_remote_replica_lane/3` retires the node, and
  `do_cluster_connect/4` has no peer to send the
  `replica_cluster_open` to; c's shard learns the revision from b's
  hello, whose install sends the heads. Real nodes show both (a copy in
  which a shard sends no heartbeat while told so; b's shard 0 suspended
  over the end of the lease and the call of `Group.connect/2`):

    * two shards, the lease ends and nothing else: c's member is back
      on b with the next probe;
    * two shards, the issue's sequence: c's member is not on b, the
      discovery is over (epoch 1, no probe pending), and it stays so
      for eight anti-entropy turns and more than a lease with the
      heartbeats arriving again; a later join of c in the same stream
      brings both members (the record is a gap for b, which asks);
    * one shard, the same sequence: c's member is back.

  The model has one shard a node (Data's requests are done by the
  shard, which owns the tables; two shards of a node would share
  tables, `shared_ets: true`, where every use of a table is a step),
  and its clock for the leases is 0. A scenario was written with what
  can be put there by a fixture: `System.monotonic_time/1` is what the
  shard was told, `expire_replica_peer/2` is the code's, a row
  `{:remote_view_info, 1, node}` stands for the lane of a second shard,
  and the anti-entropy turn is called between Data's half of the
  connect and the shard's. With the row the law "the peer's member is
  on the left node at the end" is false, and the run is the issue's:
  the probe of epoch 1 with revision 1 is answered "not ready", the
  `replica_cluster_open` arrives, the left shard's hello with the
  revision follows, the repeated probe is answered "ready", no heads
  are sent, the discovery is over and the left shard has no member.
  Without the row (one lane, the node is retired) the member is back.
  This shows that the translated code does what the issue says once
  the lane row is there; it is not a model of two shards: the row is
  written by the fixture, and nothing of a second shard runs.

  ## What is replaced

  As in step 97 (its @moduledoc), with these differences: the three
  functions of the named clusters above and the five of a start are
  the code's; `GenServer.call/3` to Data is followed by a step for a
  shard that can be killed; `Data.await_closed_local_clusters/3`, the
  first thing `Group.connect_clusters/3` does, is left out (no cluster
  is closed); Data's half of a connect is done by the shard when the
  client asks, so it is ordered with the shard's turns, where on a node
  it runs beside them. Not checked: `replica_cluster_close`, which has
  the same two requests (the issue names it); a kill inside one request
  to Data (Data is another process and is not killed); more than one
  kill; `Group.disconnect/2`; TTL leases of clusters.

  ## Numbers

  Distinct states, generated states, TLC's time on a machine with other
  searches beside it:

      issue 32, no kill                    11 075      47 446     35 s
      issue 32, killed at any moment      393 019   1 974 933    723 s
      the same, two outcomes allowed      393 186   1 975 407    604 s
      the same, requests in one step      159 384     806 356    286 s
      the same, yield_after: (step 108)   393 100   1 975 142    637 s
      the same, ets_steps: :owner         772 039   3 622 427  1 374 s
      issue 33, two lanes                  39 745     190 690     80 s
      issue 33, one lane                   27 279     111 130     51 s

  The search with two outcomes allowed ends with exactly these two: the
  law's, and the issue's (`{{[:me], [:left]}, {[], [:left, :right]}}`).
  The passes with a kill are "not exhaustive" by the checker's account,
  as in step 97 (tables that changed hands count as shared); those of
  issue 33 because the timers are started again.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_400_000
  @compile {:no_warn_undefined,
            [
              Fix.GroupEts,
              Fix.GroupRestart,
              Fix.GroupIssue32,
              Fix.GroupIssue32Props,
              Fix.GroupIssue33,
              Fix.GroupIssue33Props
            ]}

  @files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_restart.ex",
    "test/fixtures/group_issue32.ex"
  ]
  @file33 "test/fixtures/group_issue33.ex"
  @props Fix.GroupIssue32Props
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
    Enum.each(@files ++ [@file33], &Loader.compile_file/1)
    {:ok, ebin: ebin}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP104_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  # clients :lcl (left) and :rcl (right) of Fix.GroupIssue32.client/5.
  # With `kill: :told` a process of the left node kills its shard at any
  # moment after a client's :now.
  defp run32(name, ebin, left_steps, right_steps, opts) do
    {kill, opts} = Keyword.pop(opts, :kill)
    {data_call, opts} = Keyword.pop(opts, :data_call, :a_step)
    {law, opts} = Keyword.pop(opts, :law)
    shards = [{:pid, :lshard}, {:pid, :rshard}]
    killer = if(kill, do: {:pid, :kcl})

    clients =
      [
        lcl: {Fix.GroupIssue32, :client, [:left] ++ shards ++ [left_steps, killer]},
        rcl: {Fix.GroupIssue32, :client, [:right] ++ shards ++ [right_steps, killer]}
      ] ++ if(kill, do: [kcl: {Fix.GroupIssue32, :killer, [kill]}], else: [])

    report(
      name,
      Check.run(
        Map.merge(
          %{
            name: "group_issue32_#{name}",
            ebin: [ebin],
            files: @files,
            modules: @modules,
            servers: [
              lshard: {Fix.GroupIssueShard, {1, 1, 0, {:pid, :lcl}}},
              rshard: {Fix.GroupIssueShard, {2, 1, 0}}
            ],
            clients: clients,
            nodes: [
              left: [:lshard, :lcl] ++ if(kill, do: [:kcl], else: []),
              right: [:rshard, :rcl]
            ],
            keep_alive: [:lcl, :rcl],
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupIssue32.stubs(data_call))
              |> Map.drop(Fix.GroupRestart.start_up()),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            observe: {@props, :answers},
            finally: if(law, do: [{@props, law}], else: []),
            bounds: %{
              max_mailbox: 24,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: 2,
              max_timer_fires: 8,
              # 17 calls inside each other, of the shard's own code
              max_stack: 32
            },
            timeout: 1300,
            workers: 4,
            translate_timeout: 400
          },
          Map.new(opts)
        )
      )
    )
  end

  describe "issue 32" do
    # the left node connects "blue" at 1000, the right one at 2000; the
    # left client joins "room" in "blue" at 3000 and reads at 4000
    @left32 [:watch, :quiet, {:connect, "blue"}, :restart, :quiet] ++
              [{:join, "blue", "room"}, :quiet, :read]
    @right32 [{:sleep, 2000}, {:connect, "blue"}]

    test "no kill: the join is read on the peer", %{ebin: ebin} do
      left = [:quiet, {:connect, "blue"}, {:sleep, 2000}, {:join, "blue", "room"}, :quiet, :read]
      r = run32("no_kill", ebin, left, @right32, law: :read_on_the_peer)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert length(r.terminals) == 1
    end

    # The left shard is killed by another process at any moment after the
    # right client's connect has answered (the `replica_cluster_open` is
    # on its way, in the left shard's mailbox, or taken), and a request
    # to Data is a step, so the kill can come between two of them. The
    # law is false: TLC's run has the kill between the two requests.
    # (eleven minutes of TLC on a machine with nothing else to do)
    @tag :slow
    test "killed at any moment while it takes the peer's connect: found", %{ebin: ebin} do
      r =
        run32("kill", ebin, @left32, @right32 ++ [:now],
          kill: :told,
          expect_exit: [lshard: :killed],
          law: :read_on_the_peer,
          observe: false
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupIssue32Props.read_on_the_peer/1"
    end

    # Step 108: the same search without the fixture's step. The requests
    # to Data are step 97's (done by the shard, no step of their own), and
    # the scenario says where a step ends: `yield_after:` at the return
    # of a request to Data (`GenServer.call/3`, which a stub replaces),
    # in the shard that is killed.
    @tag :slow
    test "the same with yield_after: and no step of the fixture's: found", %{ebin: ebin} do
      r =
        run32("kill_yield_after", ebin, @left32, @right32 ++ [:now],
          kill: :told,
          data_call: :inline,
          yield_after: [{GenServer, :call, 3}],
          extra_steps_in: [:lshard],
          expect_exit: [lshard: :killed],
          law: :read_on_the_peer,
          observe: false
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupIssue32Props.read_on_the_peer/1"
    end

    # ... and with `ets_steps: :owner`: every write of a table that has
    # an heir ends a step (the left shard's tables have one, the right
    # shard's have none), so the kill can also come inside a request.
    # (`max_stack: 32`: code that is cut at every use of a table is
    # called through return frames, and with the default of 16 the
    # search stops as inconclusive. 23 minutes of TLC.)
    @tag :slow
    @tag timeout: 2_900_000
    test "the same with ets_steps: :owner: found", %{ebin: ebin} do
      r =
        run32("kill_ets_steps", ebin, @left32, @right32 ++ [:now],
          kill: :told,
          data_call: :inline,
          ets_steps: :owner,
          extra_steps_in: [:lshard],
          expect_exit: [lshard: :killed],
          law: :read_on_the_peer,
          observe: false,
          bounds: %{
            max_mailbox: 24,
            min_int: -10_000_000,
            max_int: 10_000_000,
            max_spawns: 2,
            max_timer_fires: 8,
            max_stack: 32
          },
          timeout: 2700
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupIssue32Props.read_on_the_peer/1"
    end

    # The same search with a law that allows the issue's outcome beside
    # the first: there are these two and no other. (Not exhaustive by the
    # checker's account, as in step 97: tables that changed hands count
    # as shared.)
    @tag :slow
    @tag timeout: 2_900_000
    test "killed at any moment: read on the peer, or the issue's outcome", %{ebin: ebin} do
      r =
        run32("kill_outcomes", ebin, @left32, @right32 ++ [:now],
          kill: :told,
          expect_exit: [lshard: :killed],
          law: :read_on_the_peer_or_stranded
        )

      assert r.kind == :pass, Check.format(r)
      assert length(r.terminals) == 2
    end

    # The same with the requests to Data as step 97 has them: no step of
    # their own. The kill comes before the shard takes the
    # `replica_cluster_open` or after it has done with it, and the join
    # is read on the peer in every run.
    @tag :slow
    @tag timeout: 2_900_000
    test "the same with the two requests in one step: nothing is found", %{ebin: ebin} do
      r =
        run32("kill_one_step", ebin, @left32, @right32 ++ [:now],
          kill: :told,
          data_call: :inline,
          expect_exit: [lshard: :killed],
          law: :read_on_the_peer
        )

      assert r.kind == :pass, Check.format(r)
      assert length(r.terminals) == 1
    end
  end

  # clients :lcl (left) and :rcl (right) of Fix.GroupIssue33.client/4.
  # The left shard's anti-entropy timer is 1000 ms and may fire `turns`
  # times; the right shard's is beyond the end of the scenario, so it
  # sends no heartbeat.
  defp run33(name, ebin, left_steps, right_steps, opts) do
    {law, opts} = Keyword.pop(opts, :law)
    {turns, opts} = Keyword.pop(opts, :turns, 2)
    shards = [{:pid, :lshard}, {:pid, :rshard}]

    report(
      name,
      Check.run(
        Map.merge(
          %{
            name: "group_issue33_#{name}",
            ebin: [ebin],
            files: @files ++ [@file33],
            modules: @modules,
            servers: [
              lshard: {Fix.GroupIssue33Shard, {1, 1_000}},
              rshard: {Fix.GroupIssue33Shard, {2, 1_000_000}}
            ],
            clients: [
              lcl: {Fix.GroupIssue33, :client, [:left] ++ shards ++ [left_steps]},
              rcl: {Fix.GroupIssue33, :client, [:right] ++ shards ++ [right_steps]}
            ],
            nodes: [left: [:lshard, :lcl], right: [:rshard, :rcl]],
            keep_alive: [:lcl, :rcl],
            stubs: Map.merge(Fix.GroupEts.stubs(), Fix.GroupIssue33.stubs()),
            timer_budgets: %{"replica.ex:3599" => turns},
            clock: :quiet,
            observe: {Fix.GroupIssue33Props, :answers},
            finally: if(law, do: [{Fix.GroupIssue33Props, law}], else: []),
            bounds: %{
              max_mailbox: 8,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: 2,
              max_timer_fires: 12
            },
            timeout: 1300,
            workers: 4,
            translate_timeout: 400
          },
          Map.new(opts)
        )
      )
    )
  end

  describe "issue 33" do
    # the right client's member joins at 100; the left shard is told the
    # time 20 s at 500 (the lease is 15 s); at 750 the left client
    # connects "blue" and the left shard takes an anti-entropy turn
    # between Data's half of the connect and its own
    # (Fix.GroupIssue33Shard); its timer fires at 1000 (a turn that was
    # replaced: nothing is done) and at 1750; read at 2500 and 2600
    @right33 [{:sleep, 100}, {:join, "room"}, {:sleep, 2400}, :read]

    defp left33(lane),
      do:
        [{:sleep, 500}] ++
          lane ++
          [{:clock, 20_000}, {:sleep, 250}, :connect_then_turn, {:sleep, 1850}, :discovery]

    # with the row of a second lane (Fix.GroupIssue33Shard): the issue's
    # sequence
    @tag :slow
    test "the lease ends between the two halves of a connect, two lanes", %{ebin: ebin} do
      r = run33("two_lanes", ebin, left33([:lane]), @right33, law: :head_recovered)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupIssue33Props.head_recovered/1"
    end

    # one shard a node, as it is: the node is retired
    @tag :slow
    test "the same with one lane: the member is back", %{ebin: ebin} do
      r = run33("one_lane", ebin, left33([]), @right33, law: :head_recovered)
      assert r.kind == :pass, Check.format(r)
    end
  end

  # Two `:peer` nodes with the whole of Group under its own supervisors
  # (Fix.GroupPeerRun.start/1), in a copy with one change: shard 0 kills
  # itself once, when a persistent term says so, at the place the issue
  # names: in the clause for `replica_cluster_open`, after
  # `Data.put_remote_cluster_epochs/7` has answered and before
  # `Data.add_cluster_node/3` is called. Its supervisor starts it again.
  describe "issue 32 on two real nodes" do
    @interval 1_000

    setup do
      ebin =
        Upstream.patched_ebin(:group, "die-between-epochs-and-route", fn dir ->
          path = Path.join(dir, "lib/group/replica.ex")
          source = File.read!(path)
          from = "            {:ok, stale} ->\n              shared =\n"

          to = """
                      {:ok, stale} ->
                        if :persistent_term.get(:gla_die_between, false) do
                          :persistent_term.erase(:gla_die_between)
                          # (`Process.exit(self(), :kill)` lets the caller go on to
                          # its next receive, which is in the second request)
                          shard = self()
                          spawn(fn -> Process.exit(shard, :kill) end)
                          receive do: (:gla_never -> :ok)
                        end

                        shared =
          """

          [_before, _after] = String.split(source, from)
          File.write!(path, String.replace(source, from, to))
        end)

      {pl, pr} = two_peers(ebin)

      for peer <- [pl, pr] do
        assert List.to_string(:peer.call(peer, :code, :which, [Group.Replica])) =~
                 "die-between-epochs-and-route"
      end

      opts = [replicated_anti_entropy_interval: @interval, replicated_peer_lease_timeout: 60_000]
      :ok = :peer.call(pr, Fix.GroupPeerRun, :start, [opts])
      :ok = :peer.call(pl, Fix.GroupPeerRun, :start, [opts])
      Process.sleep(300)
      nl = :peer.call(pl, Node, :self, [])
      nr = :peer.call(pr, Node, :self, [])
      {:ok, pl: pl, pr: pr, nl: nl, nr: nr}
    end

    defp on(peer, fun, args), do: :peer.call(peer, Fix.GroupIssuePeer, fun, args)

    defp blue(pl, pr),
      do: {on(pl, :members, ["blue", "room"]), on(pr, :members, ["blue", "room"])}

    defp routes(pl, pr), do: {on(pl, :routes, ["blue"]), on(pr, :routes, ["blue"])}

    # what is said stays so for a while (three anti-entropy turns)
    defp stays(fun) do
      for _ <- 1..6 do
        Process.sleep(div(@interval, 2))
        assert fun.()
      end
    end

    test "no kill: both route the cluster to both, and a join is on both", ctx do
      %{pl: pl, pr: pr, nl: nl, nr: nr} = ctx
      both = Enum.sort([nl, nr])
      assert on(pl, :connect, ["blue"]) == :ok
      assert on(pr, :connect, ["blue"]) == :ok
      assert until(fn -> routes(pl, pr) == {both, both} end, 100)
      assert on(pl, :member, [:la, "blue", "room"]) == :ok
      assert until(fn -> blue(pl, pr) == {[:la], [:la]} end, 100)
    end

    test "killed between the two writes: no route to the peer, and a join stays away", ctx do
      %{pl: pl, pr: pr, nl: nl, nr: nr} = ctx
      both = Enum.sort([nl, nr])
      assert on(pl, :connect, ["blue"]) == :ok
      shard = on(pl, :shard, [])
      :ok = on(pl, :die_between_the_two_writes, [])
      assert on(pr, :connect, ["blue"]) == :ok
      # the shard took the peer's `replica_cluster_open` and was started again
      assert until(fn -> on(pl, :died?, []) end, 100)
      assert until(fn -> is_pid(on(pl, :shard, [])) and on(pl, :shard, []) != shard end, 100)

      # the left node routes "blue" to itself only; the right one to both
      assert routes(pl, pr) == {[nl], both}
      assert on(pl, :member, [:la, "blue", "room"]) == :ok
      Process.sleep(200)
      assert blue(pl, pr) == {[:la], []}
      # and anti-entropy does not bring it
      stays(fn -> blue(pl, pr) == {[:la], []} and routes(pl, pr) == {[nl], both} end)

      # the other way the route is there: a join on the right node is on both
      assert on(pr, :member, [:ra, "blue", "room"]) == :ok
      assert until(fn -> blue(pl, pr) == {[:la, :ra], [:ra]} end, 100)
      stays(fn -> blue(pl, pr) == {[:la, :ra], [:ra]} end)
    end
  end

  # Two `:peer` nodes with the whole of Group, in a copy with one change:
  # while a persistent term names a shard, that shard sends no heartbeat
  # (the issue has them undelivered). The left node is the issue's b, the
  # right one its c. The left shard 0 is suspended while its lease of the
  # right node ends and `Group.connect/2` is called on the left node, so
  # that it has, in this order, the anti-entropy timer and the
  # `cluster_connect` request waiting: the issue's steps 4 to 6.
  describe "issue 33 on two real nodes" do
    @interval 500
    @lease 3_000

    defp peers33(shards) do
      ebin =
        Upstream.patched_ebin(:group, "no-heartbeats", fn dir ->
          path = Path.join(dir, "lib/group/replica.ex")
          source = File.read!(path)
          from = "  defp broadcast_replica_heartbeats(state) do\n"

          to = """
            defp broadcast_replica_heartbeats(state) do
              if :persistent_term.get(:gla_no_heartbeats, nil) == state.shard_index,
                do: state,
                else: do_broadcast_replica_heartbeats(state)
            end

            defp do_broadcast_replica_heartbeats(state) do
          """

          [_before, _after] = String.split(source, from)
          File.write!(path, String.replace(source, from, to))
        end)

      {pl, pr} = two_peers(ebin)

      opts = [
        shards: shards,
        replicated_anti_entropy_interval: @interval,
        replicated_peer_lease_timeout: @lease
      ]

      :ok = on(pr, :start, [opts])
      :ok = on(pl, :start, [opts])
      Process.sleep(300)
      {pl, pr, :peer.call(pl, Node, :self, []), :peer.call(pr, Node, :self, [])}
    end

    defp room(peer, key), do: :peer.call(peer, Fix.GroupPeerRun, :members, [key])

    # The right node has a member in a key of shard 0, and the left node
    # has it. Then no heartbeat of the right shard 0 arrives; the left
    # shard 0 is held from before the end of the lease until after it,
    # and `before_release` is done while it is held. Returns the key.
    defp expiry(pl, pr, shards, before_release) do
      key = on(pr, :key_of_shard, [0, shards])
      assert :peer.call(pr, Fix.GroupPeerRun, :member, [:ra, [{:join, key}]]) == [:ok]
      assert until(fn -> room(pl, key) == [:ra] end, 100)
      # (the acknowledgement is on its way: the right shard has no head pending)
      Process.sleep(2 * @interval)

      :ok = on(pr, :no_heartbeats, [0])
      Process.sleep(@lease - 2 * @interval)
      :ok = on(pl, :hold, [])
      Process.sleep(2 * @interval + 300)
      # the anti-entropy timer of the held shard has fired
      assert on(pl, :waiting, []) >= 1
      before_release.()
      true = on(pr, :heartbeats, [])
      :ok = on(pl, :release, [])
      key
    end

    # The control: the lease ends and nothing else happens. The left
    # shard purges the member, probes with a new epoch, and has the
    # member again.
    test "two shards, the lease ends: the member is back with the next probe" do
      {pl, pr, _nl, nr} = peers33(2)
      key = expiry(pl, pr, 2, fn -> :ok end)
      assert until(fn -> match?({1, _, _}, on(pl, :discovery, [nr])) end, 100)
      assert until(fn -> room(pl, key) == [:ra] end, 100)
      assert until(fn -> on(pl, :discovery, [nr]) == {1, false, true} end, 100)
    end

    # The issue's sequence. The probe of the expiry carries the revision
    # that `Group.connect/2` has just made; the right shard has not seen
    # it and answers "not ready"; the `replica_cluster_open` behind the
    # probe makes it ready; the probe is sent again with the same epoch,
    # the answer is "ready", and the right shard sends no heads.
    test "two shards, the lease ends between the two halves of a connect: the member stays away" do
      {pl, pr, _nl, nr} = peers33(2)

      key =
        expiry(pl, pr, 2, fn ->
          :ok = on(pl, :connect_async, ["blue"])
          Process.sleep(100)
          assert on(pl, :waiting, []) >= 2
        end)

      assert until(fn -> on(pl, :connected, []) == :ok end, 100)
      # the discovery is over: epoch 1, no probe pending, the peer known
      assert until(fn -> on(pl, :discovery, [nr]) == {1, false, true} end, 100)
      assert room(pl, key) == []
      assert room(pr, key) == [:ra]

      # and it stays so (heartbeats arrive again; eight anti-entropy turns
      # and more than a lease)
      for _ <- 1..8 do
        Process.sleep(@interval)
        assert room(pl, key) == [] and on(pl, :discovery, [nr]) == {1, false, true}
      end

      # a later join of the same stream brings both
      assert :peer.call(pr, Fix.GroupPeerRun, :member, [:rb, [{:join, key}]]) == [:ok]
      assert until(fn -> room(pl, key) == [:ra, :rb] end, 100)
    end

    # With one shard a node the lane that expires is the node's last: the
    # node is retired, `do_cluster_connect/4` has nobody to send the
    # `replica_cluster_open` to, and the right shard learns the revision
    # from the hello, which sends the heads.
    test "one shard, the same sequence: the member is back" do
      {pl, pr, _nl, nr} = peers33(1)

      key =
        expiry(pl, pr, 1, fn ->
          :ok = on(pl, :connect_async, ["blue"])
          Process.sleep(100)
          assert on(pl, :waiting, []) >= 2
        end)

      assert until(fn -> on(pl, :connected, []) == :ok end, 100)
      assert until(fn -> room(pl, key) == [:ra] end, 100)
      assert until(fn -> on(pl, :discovery, [nr]) == {1, false, true} end, 100)
    end
  end

  # Two `:peer` nodes, connected, with the compiled Group of `ebin` and
  # the fixtures for real nodes on their code paths.
  defp two_peers(ebin) do
    dir = Path.join(System.tmp_dir!(), "gla_group_issue_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    Code.put_compiler_option(:ignore_module_conflict, true)

    for file <- [
          "test/fixtures/group_peer_run.ex",
          "test/fixtures/group_two_peer.ex",
          "test/fixtures/group_issue_peer.ex"
        ],
        {mod, bin} <- Code.compile_file(file),
        do: File.write!(Path.join(dir, "#{mod}.beam"), bin)

    # (this VM has the unmodified Group on its path; `ebin` can be a copy)
    others = Enum.reject(:code.get_path(), &(to_string(&1) =~ "/upstream/group-"))
    paths = Enum.flat_map([dir, ebin | others], &[~c"-pa", to_charlist(&1)])
    id = System.unique_integer([:positive])

    nodes =
      for side <- [:left, :right] do
        {:ok, peer, node} =
          GlaPlus.NodeRestarts.start_peer(%{
            name: :"gla_group_issue_#{side}#{id}",
            host: ~c"127.0.0.1",
            longnames: true,
            args: paths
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
    true = :peer.call(pl, Node, :connect, [nr])
    {pl, pr}
  end

  defp until(fun, tries) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && until(fun, tries - 1)
    end
  end
end
