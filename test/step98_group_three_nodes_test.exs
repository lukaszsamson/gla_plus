defmodule GlaPlus.Step98GroupThreeNodesTest do
  @moduledoc """
  phoenixframework/group (054b6cc, unmodified; see step 90): a shard of
  `Group.Replica` on each of three nodes. Step 94 has two
  (test/step94_group_two_shards_test.exs); the shards, the stubs and
  what they leave out are step 94's (its @moduledoc), with the priority
  turn as the code has it (fifteen clauses).

  ## What runs

  A client on each node (Fix.GroupThree.client/2) starts the shard of
  its node, sends it the requests `Group.join/3`, `leave/2` and
  `register/3` send, and reads it. A client asks the shard of its own
  node only, so what is read is three answers, one from each node, and
  a law is the whole of the three (Fix.GroupThreeProps.expected/1), for
  every run that ends. The clock is `:quiet`; the anti-entropy timer is
  held; a mailbox holds 8.

  The steps of a scenario are data (Fix.GroupThreeSteps), and three
  real nodes do the same steps with the whole of Group through its
  public functions (Fix.GroupThreePeer on `GlaPlus.ThreeNodes`). Each
  scenario below has one outcome in the model, and the three nodes
  showed it.

  ## How the shards come to know each other

  Not all at once: three shards that start at the same moment and find
  each other are 144 122 states before anything is asked (three
  `init/1` and three handshakes, each beside the others), and with the
  links made one by one for shards that run (`Node.connect/1`: both
  shards hear `nodeup` and both ask) 134 445. A shard that starts asks
  the shards of the nodes its node has a link to (replica.ex:451), and
  the one that is asked answers: that handshake has one end. So a's
  shard starts, then b's with the link a - b there, then c's with b - c
  there (895 states), and a - c is made with `Node.connect/1` (11 411
  with the reads). A handshake of two shards that both ask about
  triples what follows (one such link 10 035 states, two 41 610, three
  134 445); the reason was not looked for (the guess: it ends in
  several states that no client can tell apart).

  ## What was checked

  Every node linked to every other:

    * found: every shard has a peer shard on both other nodes.
    * join; leave: a's join is read on a, b and c, and so is its leave.
    * link_goes: b and c are members; a - c goes. a still has b's member
      and not c's; b and c have both. With a - c back a has both.
    * cut: a is a member; b leaves a and then c; b joins, c joins. b
      has its own member only, a and c have a's and c's. b comes back
      to a: a has all three, b has a's and its own, c has a's and its
      own: neither b has c's nor c has b's, though a has both. Nothing
      is passed on by a third node ("a transitive claim for another
      node's pid is rejected", replica.ex:122). b comes back to c: all
      have all.

  No a - c link, and none made by a send (`auto_connect: false`):

    * line_join: a and c join. a has its own member, c its own, b both.
      With a - c made, all have both.
    * line_link_goes: the same, and b - c goes: b still has a's member.
    * line_conflict: a and c register "k". a names itself and c names
      itself, each with its own claim only, for as long as there is no
      a - c link; b has both claims and names c (the later time).
      Nobody is sent a signal. When a - c is made, a is sent
      `{:group_registry_conflict, "k", meta}` and all name c.

  No links at the start:

    * apart_conflict: a, b and c register "k", in that order. a - b is
      made: both name b, a is sent the signal. b - c is made: b and c
      name c, b is sent the signal, and a has no claim of "k" at all
      and names nobody: its own claim lost to b's, b took its own back
      when it lost to c's, and c's does not come to a. So while there
      is no a - c link "k" is registered on b and c and free on a (a
      registration on a would be answered :ok). a - c is made: all name
      c.
    * the same with equal times and the pids in the order c, b, a (the
      rule is the greatest `{time, pid}`,
      `select_registry_claim_winner/4`): a keeps the key throughout; b
      is sent the signal with a - b. With b - c, b has a's claim and
      names a, and does not have c's claim: c has taken it back, though
      c has no link to a and b's own registration is gone. That was
      not what the law first said (b with both claims, c naming
      itself), and it is the next scenario. With a - c all name a. Not
      done on real nodes (two real registrations do not have the same
      time; step 94 has that with a patched clock).
    * withdrawn: a registers "k"; b registers it later and unregisters
      it; then a - b is made. a's client is sent
      `{:group_registry_conflict, "k", meta}`, a's claim is gone, and
      "k" is nobody's on a and on b. What a is sent of b is b's
      journal, the registration and then its withdrawal, and the
      registration is decided against a's when it is applied. Three
      real nodes show it, and so do two with nothing of this project
      (docs/upstream_repro/group/withdrawn_registration.exs: also when
      the later registrant is killed instead; not when the registration
      that ended is the earlier one). Whether that is meant is the
      maintainers' to say.

  These are what the code does. That a node names nobody, or another
  owner than its neighbour, while two nodes of three have no link is
  the design (no node passes on what it has of another); with the
  default `connect_all` and `:global`'s prevention of overlapping
  partitions such a partition does not last on real nodes (step 96).

  Every client registering "k" at the same moment with all links
  (connected_conflict; the law: of those answered :ok the one with the
  latest time keeps the key on all three, the other ones answered :ok
  are sent the signal, the rest were refused) did not end in 23
  minutes and is no part of what passed.

  Copies with one change:

    * a node that goes takes every other node's members
      (`purge_node/3`): line_link_goes finds it. On two nodes the copy
      is the code, and step 94's scenario and law of a member across a
      partition hold for it: a law that needs three nodes.
    * one node decides equal times the other way (step 94's):
      line_conflict with equal times finds it.
    * a join that no shard keeps (step 94's): join finds it.

  ## Real nodes

  `GlaPlus.ThreeNodes` starts the nodes with `-connect_all false` (and
  `-kernel dist_auto_connect never` where the scenario has
  `auto_connect: false`), as the model has them. Group uses the
  distribution through `:net_kernel.monitor_nodes/1`, `Node.list/0` and
  `:erlang.send_nosuspend/3` with `:noconnect`, never `:global`, and
  makes no connection itself except after a busy link
  (Group.PeerReconnect), so these flags change nothing Group does; they
  keep a partition of two nodes of three in place, which nodes with
  the defaults would not. The anti-entropy interval is five minutes on
  the nodes, so no turn of it is in a run, as in the model. One run of
  each scenario.

  ## Not checked

  What step 94 lists (a busy link, snapshots, restarts, leases, more
  than one shard a node, named clusters, subscribers, a resolver), and:
  three shards that start or find each other at the same moment;
  requests on two nodes at the same moment (the clients' steps are
  100 ms apart or more, and everything is quiet between them); a turn
  of anti-entropy; a member that dies.

  ## Numbers

  A scenario is a module of 8.6 MB, 4 to 5 s of translation. TLC, four
  workers, on a machine that was doing other things (distinct states,
  generated, seconds):

      found                11 411       50 089     19
      join                 51 815      244 228     63
      leave                57 080      261 892     71
      link_goes           102 521      473 560    126
      cut                 390 170    1 899 346    435
      line_join            30 789      146 538     43
      line_link_goes       17 842       79 383     26
      line_conflict       102 419      681 086    148
      apart_conflict      607 336    3 600 062    905
      the same, equal     393 040    1 983 392    495
      withdrawn            35 542      188 597     43

  The copies: 17 848 (a node that goes takes all, found), 38 552 (the
  same on two nodes, passes), 31 722 (equal times the other way,
  found), 51 815 (a join nobody keeps, found). A law that is false
  takes a second run of TLC for the outcomes.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Loader, ThreeNodes, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_500_000
  @compile {:no_warn_undefined,
            [
              Fix.GroupEts,
              Fix.GroupPrune,
              Fix.GroupTwo,
              Fix.GroupThree,
              Fix.GroupThreePeer,
              Fix.GroupThreeProps,
              Fix.GroupThreeSteps
            ]}

  @files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_three.ex"
  ]
  @steps "test/fixtures/group_three_steps.ex"
  @props Fix.GroupThreeProps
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
    dir = Path.join(System.tmp_dir!(), "gla_group_three_#{System.unique_integer([:positive])}")

    :ok =
      ThreeNodes.compile(dir, [
        "test/fixtures/group_peer_run.ex",
        @steps,
        "test/fixtures/group_three_peer.ex"
      ])

    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, ebin: ebin, dir: dir}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP98_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  # The scenario `name` of Fix.GroupThreeSteps: clients :acl, :bcl and
  # :ccl of Fix.GroupThree.client/2, one on each node; each starts the
  # shard of its node.
  #
  # `law:` the function of Fix.GroupThreeProps that says what the three
  # clients answered (by default the one of the scenario's name).
  # `times:` what `System.system_time/0` is on a, b and c. `order:` the
  # order in which the clients are declared: the model orders pids by
  # it (`PidRank`), the last is the greatest.
  defp three(name, ebin, opts \\ []) do
    {law, opts} = Keyword.pop(opts, :law, name)
    {order, opts} = Keyword.pop(opts, :order, [:acl, :bcl, :ccl])
    {times, opts} = Keyword.pop(opts, :times, {1, 2, 3})
    {tag, opts} = Keyword.pop(opts, :tag, "")
    {links, auto, [a_steps, b_steps, c_steps]} = Fix.GroupThreeSteps.steps(name, times)
    clients = {{:pid, :acl}, {:pid, :bcl}, {:pid, :ccl}}

    declared = [
      acl: {Fix.GroupThree, :client, [clients, a_steps]},
      bcl: {Fix.GroupThree, :client, [clients, b_steps]},
      ccl: {Fix.GroupThree, :client, [clients, c_steps]}
    ]

    report(
      "#{name}#{tag}",
      Check.run(
        Map.merge(
          %{
            name: "group_three_#{name}#{tag}",
            ebin: [ebin],
            files: @files,
            modules: @modules,
            clients: Enum.map(order, &{&1, Keyword.fetch!(declared, &1)}),
            nodes: [a: [:acl], b: [:bcl], c: [:ccl]],
            links: links,
            auto_connect: auto,
            keep_alive: [:acl, :bcl, :ccl],
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupTwo.stubs())
              |> Map.merge(Fix.GroupPrune.stubs()),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            observe: {@props, :answers},
            finally: [{@props, law}],
            bounds: %{
              max_mailbox: 8,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: 3,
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

  # three real nodes do the steps of the scenario
  defp nodes(name, dir) do
    {links, auto, _steps} = Fix.GroupThreeSteps.steps(name)

    ThreeNodes.run(dir, Fix.GroupThreePeer, [:"#{name}_a", :"#{name}_b", :"#{name}_c"],
      links: links,
      auto_connect: auto
    )
  end

  describe "one outcome in the model" do
    for name <- [:found, :line_join, :line_link_goes, :withdrawn] do
      @tag scenario: name
      test "#{name}", %{ebin: ebin} do
        r = three(unquote(name), ebin)
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert r.terminals == [@props.expected(unquote(name))]
      end
    end

    # (minutes of TLC)
    for name <- [:join, :leave, :link_goes, :cut, :line_conflict, :apart_conflict] do
      @tag :slow
      @tag scenario: name
      test "#{name}", %{ebin: ebin} do
        r = three(unquote(name), ebin)
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert r.terminals == [@props.expected(unquote(name))]
      end
    end

    # Equal times: the pids decide (`registry_conflict_order_key/4`,
    # `{time, pid}`). The clients are declared c, b, a, so a's is the
    # greatest pid.
    @tag :slow
    @tag scenario: :apart_tie_a
    test "apart_conflict with equal times, a's client the greatest pid", %{ebin: ebin} do
      r =
        three(:apart_conflict, ebin,
          times: {1, 1, 1},
          order: [:ccl, :bcl, :acl],
          law: :apart_tie_a,
          tag: "_tie_a"
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [@props.expected(:apart_tie_a)]
    end

    # (No test of `:connected_conflict`, every client registering "k"
    # at the same moment with all links: the search did not end in 23
    # minutes. The steps and the law are in the fixtures.)
  end

  # `:withdrawn` passes above because its law is what the code does: a's
  # registration is ended by one that b had taken back. Under a law that
  # is not written for the scenario, `GlaPlus.Laws.live_owner_kept/4`
  # (step 107), the same run is a counterexample: a registered "k", was
  # answered :ok and lives, and at the end "k" is nobody's on a and on b.
  # (c has no link and no part: the law is about a and b.)
  describe "a live owner is kept" do
    @tag scenario: :withdrawn_law
    test "withdrawn: a's registration is lost while a lives", %{ebin: ebin} do
      law =
        Laws.live_owner_kept({@props, :a_registered}, {@props, :owner_read}, a: :acl, b: :bcl)

      r = three(:withdrawn, ebin, tag: "_law", finally: [law], observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "GlaPlus.Laws.Distributed.live_owner_kept/5"
    end
  end

  # That the laws can fail: copies of the checkout with one change.
  describe "a mutant of Group.Replica" do
    # data.ex:2173, `purge_node/3`, which a shard does when a node is
    # gone: the members of every other node are taken, not those of the
    # node that is gone. On two nodes there is one other node, so the
    # copy does what the code does (the last test: step 94's scenario
    # and law hold for it). On three, b loses a's member when c goes.
    test "a node that goes takes every other node's members: three nodes find it", _ctx do
      r = three(:line_link_goes, purge_mutant(), tag: "_mutant")
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupThreeProps.line_link_goes/1"
    end

    @tag :slow
    test "the same mutant on two nodes: step 94's law holds", _ctx do
      # the left member joins at 1000, the nodes part at 2000, the right
      # shard is read at 3000 and the left one at 3500, the heal is at
      # 4000 (test/step94_group_two_shards_test.exs)
      left =
        [:quiet, {:join, "room"}, :quiet, :read, :part, {:sleep, 1500}, :mine] ++
          [{:sleep, 500}, :heal, :quiet, :read]

      right = [{:sleep, 3000}, :mine, {:sleep, 2500}, :read]
      shards = [{:pid, :lshard}, {:pid, :rshard}]

      r =
        Check.run(%{
          name: "group_three_two_mutant",
          ebin: [purge_mutant()],
          files: Enum.take(@files, 3),
          modules: @modules,
          servers: [lshard: {Fix.GroupTwoShard, 1}, rshard: {Fix.GroupTwoShard, 2}],
          clients: [
            lcl: {Fix.GroupTwo, :client, [{:pid, :lshard}] ++ shards ++ [{:pid, :rcl}, left]},
            rcl: {Fix.GroupTwo, :client, [{:pid, :rshard}] ++ shards ++ [{:pid, :lcl}, right]}
          ],
          nodes: [left: [:lshard, :lcl], right: [:rshard, :rcl]],
          keep_alive: [:lcl, :rcl],
          stubs:
            Fix.GroupEts.stubs()
            |> Map.merge(Fix.GroupTwo.stubs())
            |> Map.merge(Fix.GroupPrune.stubs())
            |> Map.merge(Fix.GroupTwo.turns()),
          timer_budgets: %{"replica.ex:3599" => 0},
          clock: :quiet,
          observe: {Fix.GroupTwoProps, :answers},
          finally: [
            {Fix.GroupTwoProps, :both_read_the_same},
            {Fix.GroupTwoProps, :gone_while_parted}
          ],
          bounds: %{max_mailbox: 8, min_int: -10_000_000, max_int: 10_000_000, max_spawns: 1},
          timeout: 1300,
          workers: 4,
          translate_timeout: 400
        })

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    # step 94's mutant (replica.ex:6227): of two claims with equal
    # times the shard of the node with the smaller name takes the
    # smaller pid. With the time 1 on every node the unmodified code
    # ends as with 1, 2 and 3 (c's client is the greatest pid). In the
    # copy a, when it has c's claim, keeps its own.
    # (minutes of TLC)
    @tag :slow
    test "one node decides equal times the other way: found", %{ebin: ebin} do
      r = three(:line_conflict, ebin, times: {1, 1, 1}, tag: "_tie")
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [@props.expected(:line_conflict)]

      mutant =
        Upstream.patched_ebin(:group, "mutant-tie-one-side", fn dir ->
          path = Path.join(dir, "lib/group/replica.ex")
          source = File.read!(path)

          from = """
                  registry_conflict_order_key(name, key, {pid, meta, time}, resolver)
                end,
                fn -> nil end
          """

          to = """
                  registry_conflict_order_key(name, key, {pid, meta, time}, resolver)
                end,
                fn {t1, p1}, {t2, p2} ->
                  if t1 == t2 and node() == min(node(p1), node(p2)),
                    do: p1 <= p2,
                    else: {t1, p1} >= {t2, p2}
                end,
                fn -> nil end
          """

          [_before, _after] = String.split(source, from)
          File.write!(path, String.replace(source, from, to))
        end)

      r = three(:line_conflict, mutant, times: {1, 1, 1}, tag: "_tie_mutant")
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupThreeProps.line_conflict/1"
    end

    # step 94's mutant (data.ex:1629): a join is answered :ok and no
    # shard keeps the member
    @tag :slow
    test "a join that no shard keeps: found", _ctx do
      mutant =
        Upstream.group_data_mutant_ebin(
          "mutant-join-not-kept",
          """
              :ets.insert(
                table,
                Enum.map(entries, fn {cluster, key, pid, meta, time, node} ->
                  {{cluster, key, pid}, meta, time, node}
                end)
              )
          """,
          "    _ = table\n"
        )

      r = three(:join, mutant, tag: "_mutant")
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupThreeProps.join/1"
    end
  end

  defp purge_mutant do
    Upstream.patched_ebin(:group, "mutant-nodedown-takes-all", fn dir ->
      path = Path.join(dir, "lib/group/replica/data.ex")
      source = File.read!(path)

      from = """
              {{{:"$1", :"$2", :"$3"}, :"$4", :"$5", :"$6"}, [{:==, :"$6", dead_node}],
      """

      to = """
              {{{:"$1", :"$2", :"$3"}, :"$4", :"$5", :"$6"}, [{:"/=", :"$6", node()}],
      """

      [_before, _after] = String.split(source, from)
      File.write!(path, String.replace(source, from, to))
    end)
  end

  # Their steps are at moments of a real clock, 250 to 500 ms apart, and
  # what one node does has to reach the next in between: they run alone.
  describe "three real nodes show the model's outcome" do
    @describetag :timing

    for name <-
          [:found, :join, :leave, :link_goes, :cut, :line_join, :line_link_goes] ++
            [:line_conflict, :apart_conflict, :withdrawn] do
      @tag real: name
      test "#{name}", %{dir: dir} do
        assert nodes(unquote(name), dir) == @props.expected(unquote(name))
      end
    end
  end
end
