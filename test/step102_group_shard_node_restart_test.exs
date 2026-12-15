defmodule GlaPlus.Step102GroupShardNodeRestartTest do
  @moduledoc """
  phoenixframework/group (054b6cc, unmodified; see step 90): the shard
  of a node that goes on is started again (step 97) while the other
  node is stopped and started under its name (step 101). Step 101
  listed the two together as not checked. A reviewer said what would
  happen; docs/upstream_repro/group/shard_restart_while_peer_restarts.exs
  is that on two real nodes with nothing of this project.

  ## What it is about

  The shards are the only processes of Group that are told of nodes
  and purge what a node had (`:net_kernel.monitor_nodes/1`,
  replica.ex:367; `Group.PeerReconnect` subscribes too and purges
  nothing), and the tables are `Group.Replica.Data`'s: a shard that
  its supervisor starts again has the tables of the first. If no
  shard of a is told `nodedown` of b (the shard that ends had it in
  its mailbox, or there was none at that moment), the new shard finds
  b's rows and b's generation in the tables. `Group.Replica.init/1`
  gives every peer it finds a lease from that moment (replica.ex:418
  to 446) and does not look whether the node is connected. When b
  starts again in a new VM its generation has the integer the old one
  had (step 101: 2 and 2 on real nodes), its hello is neither the
  generation a has nor a newer one (`stale_generation?`,
  replica.ex:573), and a's shard drops it until the lease has ended.

  ## What runs

  Step 101's clients and steps (Fix.GroupNodeRestartSteps), with two
  more steps on a (Fix.GroupShardNodeRestart): `:lose_shard`, a's
  shard is killed and is gone, and `:shard_again`, a shard is started
  that is given the tables of the first and does
  `Group.Replica.init/1` (step 97's way: the tables have an heir, a's
  client). What a shard does when it starts is the code's own here
  (`Fix.GroupRestart.start_up/0` is not replaced). The integers of the
  generations of the old b and of the new one are 1 and 1.

  a and b are members of "room" and "k" is b's. Then, 100 ms apart:

    * shard_told: b stops, a's shard is lost, a shard is started. The
      shard that was lost had been told `nodedown`.
    * shard_not_told: a's shard is lost, b stops, a shard is started.
      No shard of a is told.

  b starts again, b2 joins "room" and registers "k", a makes the link.
  Read on a before, after the shard has started and 500 ms after the
  link; on b2 600 ms after the link.

  ## What was found

  One outcome each in the model, and two real nodes showed it (one
  run each in a run of this file; a lease of ten minutes there, so
  that none ends):

    * shard_told: nothing of the old b is in the tables the new shard
      finds. With the link both have a's member and b2's, "k" is
      b2's, each shard has the other as its peer.
    * shard_not_told: the new shard has the old b's member, its
      registration and its generation. 500 ms after the link a still
      names the process of the node that is gone as a member of "room"
      and as the owner of "k", has no peer, and has not b2's member
      or registration; b2 has its own member and registration only,
      though a's shard is its peer. b2 is sent no signal.
    * shard_not_told with the integers 1 and 2 (model only): as
      shard_told after the link. (On real nodes the same was seen with
      a new VM that makes unique integers before Group starts: case 5
      of the script.)
    * shard_not_told_lease (model only, `:slow`): ... and then the
      lease ends. Time does not move in these models
      (`System.monotonic_time/1` is 0 and the anti-entropy timer is
      held), so here it is moved by hand: a `{:turn, ms}` step is one
      turn of a shard's anti-entropy timer with the shard's clock at
      `ms`, and what a shard does when a lease has ended is the code's
      own (`expire_stale_replica_peers/1` and `expire_replica_peer/2`
      are not replaced). After a turn of a's shard with its clock at
      16 s, a turn of b2's and one more of a's, both have a's member
      and b2's, "k" is b2's, and each has the other as its peer. One
      order of turns, not a search over when timers fire.

  So the model has what the real nodes have, with the integers a new
  VM gives. How long it lasts is not something these models say by
  themselves: in the first three time stands still and no lease ends,
  which is "for ever"; on real nodes it was the lease timeout counted
  from the start of a's shard (15.0 to 15.1 s with the default, 4.0 to
  4.1 s with 4 s, six runs of the script), and never longer.

  ## Real nodes

  As in step 101 (Fix.GroupNodeRestartPeer). A shard of a real node is
  never gone, its supervisor starts another at once: there
  `:lose_shard` suspends the shard (`:sys.suspend/1`) and
  `:shard_again` kills it, and the supervisor's new shard is waited
  for. What the shard is sent between the two steps is lost in both.

  ## Not checked

  A shard that ends by itself at the moment of the `nodedown` (the
  steps place the loss before or after it); more than one shard a
  node; a b that comes back after the lease has ended; a's shard
  started again twice; what step 101 lists. The searches are not
  exhaustive by the checker's account, as step 97's `again`: tables
  that changed hands count as shared, and their uses inside a closure
  are one step. No other process uses them while a shard has them.

  ## Numbers

  Distinct states, states generated and seconds of TLC (one run each,
  four workers, on a machine that ran other searches too):

      shard_told                  29 669      141 533     91
      shard_not_told               5 549       20 993     23
      shard_not_told (1, 2)       29 657      141 494     99
      shard_not_told_lease        23 959      111 515     66   :slow

  The file with the slow search (four searches, two runs on real
  nodes) took 330 s.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, RealOutcome, TwoNodes, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_500_000
  @compile {:no_warn_undefined,
            [
              Fix.GroupEts,
              Fix.GroupRestart,
              Fix.GroupShardNodeRestart,
              Fix.GroupShardNodeRestartProps,
              Fix.GroupNodeRestartPeer,
              Fix.GroupNodeRestartSteps
            ]}

  @files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_restart.ex",
    "test/fixtures/group_node_restart.ex",
    "test/fixtures/group_shard_node_restart.ex"
  ]
  @steps "test/fixtures/group_node_restart_steps.ex"
  @props Fix.GroupShardNodeRestartProps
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
    Enum.each(@files ++ [@steps], &Loader.compile_file/1)

    dir =
      Path.join(System.tmp_dir!(), "gla_group_shard_node_#{System.unique_integer([:positive])}")

    peer_files = [
      "test/fixtures/group_peer_run.ex",
      @steps,
      "test/fixtures/group_node_restart_peer.ex"
    ]

    :ok = TwoNodes.compile(dir, peer_files)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, ebin: ebin, dir: dir}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP102_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  # The scenario `name` of Fix.GroupNodeRestartSteps with the clients of
  # Fix.GroupShardNodeRestart.client/3 (:acl, :bcl, and :bcl2 on the
  # node b when it has started again). `counters:` the integers of the
  # generations of the old b and of the new one. `law:` the function of
  # Fix.GroupShardNodeRestartProps.
  defp model(name, ebin, opts \\ []) do
    {law, opts} = Keyword.pop(opts, :law, name)
    {counters, opts} = Keyword.pop(opts, :counters, {1, 1})
    {stubs, opts} = Keyword.pop(opts, :stubs, %{})
    {unstub, opts} = Keyword.pop(opts, :unstub, [])
    {links, auto, [a, b, b2]} = Fix.GroupNodeRestartSteps.steps(name, counters)
    clients = {{:pid, :acl}, {:pid, :bcl}}

    report(
      "#{law}",
      Check.run(
        Map.merge(
          %{
            name: "group_shard_node_restart_#{law}",
            ebin: [ebin],
            files: @files,
            modules: @modules,
            clients: [
              acl: {Fix.GroupShardNodeRestart, :client, [:a, clients, a]},
              bcl: {Fix.GroupShardNodeRestart, :client, [:b, clients, b]}
            ],
            nodes: [a: [:acl], b: [:bcl]],
            links: links,
            auto_connect: auto,
            restart: [b: [bcl2: {Fix.GroupShardNodeRestart, :client, [:b2, clients, b2]}]],
            keep_alive: [:acl, :bcl, :bcl2],
            # a's first shard, which :lose_shard kills
            expect_exit: [spawned1: :killed],
            # what a shard does when it starts is the code's own (step 97)
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupRestart.stubs())
              |> Map.drop(Fix.GroupRestart.start_up())
              |> Map.merge(stubs)
              |> Map.drop(unstub),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            observe: {@props, :answers},
            finally: [{@props, law}],
            bounds: %{
              # (a's client has the eighteen tables' transfers in its mailbox)
              max_mailbox: 24,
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

  describe "one outcome in the model" do
    for name <- [:shard_told, :shard_not_told] do
      @tag scenario: name
      test "#{name}", %{ebin: ebin} do
        r = model(unquote(name), ebin)
        assert r.kind == :pass, Check.format(r)
        assert r.terminals == [@props.expected(unquote(name))]
      end
    end

    @tag scenario: :shard_not_told_newer
    test "shard_not_told, the new generation with a greater integer", %{ebin: ebin} do
      r = model(:shard_not_told, ebin, counters: {1, 2}, law: :shard_not_told_newer)
      assert r.kind == :pass, Check.format(r)
      assert r.terminals == [@props.expected(:shard_not_told_newer)]
    end
  end

  # The lease: time is moved by hand. `System.monotonic_time/1` in a
  # shard is what the scenario's `{:turn, ms}` step says, that step is
  # a turn of the anti-entropy timer (which is held), and what a shard
  # does when a lease has ended is the code's own.
  @tag :slow
  @tag scenario: :shard_not_told_lease
  test "shard_not_told, and the lease ends", %{ebin: ebin} do
    r =
      model(:shard_not_told_lease, ebin,
        stubs: %{{System, :monotonic_time, 1} => {Fix.GroupShardNodeRestart, :monotonic_time}},
        unstub: [
          {Group.Replica, :expire_stale_replica_peers, 1},
          {Group.Replica, :expire_replica_peer, 2}
        ]
      )

    assert r.kind == :pass, Check.format(r)
    assert r.terminals == [@props.expected(:shard_not_told_lease)]
  end

  describe "real nodes show the model's outcome" do
    for name <- [:shard_told, :shard_not_told] do
      @tag real: name
      test "#{name}", %{dir: dir} do
        expected = @props.expected(unquote(name))

        run = fn ->
          TwoNodes.run(
            dir,
            Fix.GroupNodeRestartPeer,
            :"#{unquote(name)}_a",
            :"#{unquote(name)}_b",
            restart: [right: :"#{unquote(name)}_b2"]
          )
        end

        RealOutcome.check(dir, run, &(&1 == expected), expected)
      end
    end
  end
end
