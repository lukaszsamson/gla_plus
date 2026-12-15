defmodule GlaPlus.Step101GroupNodeRestartTest do
  @moduledoc """
  phoenixframework/group (054b6cc, unmodified; see step 90): a shard of
  `Group.Replica` on each node, and a node that stops and starts again
  under its name (`GlaPlus.Node`, step 99). Steps 94 and 98 have the
  shards on nodes that go on, step 97 a shard or `Group.Replica.Data`
  that is started again on a node that goes on. Here the node goes:
  its processes, tables and timers with it, and every link.

  ## What a node that starts again is for Group

  A new VM: `Group.Replica.Data.init/1` makes new, empty tables and a
  generation, `{System.unique_integer([:monotonic, :positive]),
  make_ref()}` (`WireProtocol.new_generation/0`). The integer starts
  again with the VM: on two real nodes the node that was stopped and
  started had `{2, ref}` before and `{2, another ref}` after. So the
  new generation is not "newer" than the old one for
  `WireProtocol.generation_newer?/2`, which compares the integers, and
  a shard that still had the old generation of the node would take the
  new shard's hello for a stale one (replica.ex:573). It does not have
  it: a shard that is told `nodedown` purges the rows, the claims and
  the cursors of that node and deletes what it has of its authority
  (replica.ex:1348 to 1404), and a node is told `nodedown` before it
  can be told `nodeup` for the same name. The comment at
  wire_protocol.ex:8 says that this is the design. The second mutant
  below is that fence taken away.

  ## What runs

  As in step 98: a client on each node (Fix.GroupNodeRestart.client/3)
  starts the shard of its node, sends it the requests `Group.join/3`
  and `register/3` send, and reads it; a client asks the shard of its
  own node only. a's client stops b and starts it
  (`GlaPlus.Node.stop/1`, `start/1`); the client of the node that has
  started again, b2, is a process of `restart:` and starts a shard as
  the first one did, with the same integer in its generation (1 and 1;
  one test has 1 and 2). No link comes back by itself: a client makes
  it (`Node.connect/1`).

  A law is the whole of what the clients answered, for every run that
  ends (Fix.GroupNodeRestartProps). What is read of a shard is the
  members of "room", their count, the owner of "k" and whose claims of
  "k" it has. The clock is `:quiet`, the anti-entropy timer is held, a
  mailbox holds 8, and the clients' steps are 100 ms apart or more
  except where a scenario says "at one moment". Every pass below is
  exhaustive within those bounds unless it says otherwise.

  The steps are data (Fix.GroupNodeRestartSteps), and real nodes do the
  same steps with the whole of Group through its public functions
  (Fix.GroupNodeRestartPeer on `GlaPlus.TwoNodes` and
  `GlaPlus.ThreeNodes`: the node is stopped with `:peer.stop/1` and
  started again under its name). Every scenario with real nodes below
  has one outcome in the model, and the nodes showed it (one run each
  in a run of this file).

  ## What was checked

  Two nodes, a and b:

    * stops: a and b are members and "k" is b's. b stops. a has its
      own member only, the count 1, no owner and no claim of "k", no
      peer shard and no generation of b. A process that monitors the
      group on a real node is sent `:left` and `:unregistered` with
      the reason `:nodedown` (real nodes only: the model's shards
      notify nobody).
    * stops_mid_join: b is stopped at any moment of a join of its
      client. The client was answered or was not, and a has its own
      member only in both (model only).
    * again: ... and b starts. The new shard has nothing. With the
      link, a's member is on b2 and nothing of the old b is anywhere;
      b2's join is on both.
    * registers_again: "k" was the old b's; b2 registers "k" before
      there is a link. With the link both name b2, with its claim
      only, and b2 is sent nothing.
    * registers_on_a: "k" was the old b's, with the time 2. After the
      stop a registers "k" with the time 1. b starts and the link is
      made: a keeps "k" on both nodes and is sent nothing.
    * apart: a takes the link, b stops and starts while they are
      apart, b2 joins, the link is made: both have a's member and
      b2's, and a had no generation of b from the moment it took the
      link.
    * apart_registers: while apart a registers "k" (the time 1) and
      then b (the time 2). b stops and starts while apart; the link is
      made. a keeps "k" and is sent nothing. (With no stop a would be
      sent the signal: the later time keeps the key, step 94. The
      registration that would have won is gone with its node.)
    * held: a's shard is busy (it takes nothing for 700 ms) while b's
      client joins, b stops and starts and the link is made. When it
      goes on it has an acknowledgement of b's shard and the join of
      the old b waiting, then `nodedown`, `nodeup` and the new shard's
      `peer_connect`. It takes the acknowledgement, and its priority
      turn takes the news of the node and what the new shard has sent
      by then before the join: a record of the old b taken after the
      node is known to be gone, in some runs after the new hello. The
      old member is on neither node.
    * held_registers: the same with a request of a process of a to
      register "k" waiting in the shard's mailbox, and behind it a
      registration of "k" by the old b with the later time (b's
      client does not join). The request is answered :ok after
      `nodedown` ("k" is free on a), and the old b's registration,
      taken after it, is decided against nobody: a's process keeps
      "k" on both nodes and is sent nothing.

  So the two questions of step 97 and 98, asked of a node that starts
  again:

    * Does the peer still have the authority of the old incarnation,
      and is a join on the new node delayed by it? No: `nodedown`
      deletes it (stops, apart), and a join made at the moment the
      link comes back to a shard that runs is on the other node
      (joins_at_once, one outcome). A join can still be late: when the
      link is there before Group starts on the node (a node that
      connects when it boots and starts its applications after), the
      new shard asks a's, a's answers, and a join made at that moment
      is in heads that a's shard has before the new shard's hello and
      drops. Two outcomes (joins_before_shard): the join is on a, or
      it is not; with one anti-entropy turn of each shard it is
      (joins_before_shard_quick, not exhaustive: a timer is pending
      where the search ends). That is step 94's early join, which a
      first start has as well, and no authority of the old b is in it.
      The real nodes showed the outcome with the join on a.
    * Can a record of the old incarnation retire a live registration
      (step 98 found that a registration which was taken back while
      the nodes were apart retires the other node's when the journal
      is replayed)? Not in what was checked. The journal of the old b
      is gone with its tables, so nothing of it is replayed
      (registers_on_a, apart_registers), and a record of it that is
      still in a mailbox when the node is known to be gone is dropped
      (held, held_registers). What a had applied of it before
      `nodedown` it had applied while the node was up; a registration
      of a that lost to it then lost to a node that was there.

  Three nodes (b stops; a asks for it):

    * three: every node linked to every other, a, b and c members.
      With b gone a and c have each other's member. b2 makes its link
      to a and then to c: it has a's member with the first and c's
      with the second (nothing is passed on); its join is on all.
    * three_line: a - b and b - c and no a - c link
      (`auto_connect: false`), a and c members. b had both; with b
      gone a and c have their own; b2 has both again and its join is
      on a and on c.

  Copies with one change:

    * a shard that is told `nodedown` keeps the node's rows: stops
      finds it (a still lists b's member). Step 94's law of a member
      across a partition would too: nothing here that needs a node to
      stop.
    * a shard that is told `nodedown` keeps the node's generation:
      again finds it. a's shard never has the new shard as its peer,
      a's member is not on b2 and b2's join is not on a, for as long
      as no lease ends (none does in the model). A partition does not
      find it: `parted` passes for the copy with the outcome and the
      number of states of the code, and so do the scenarios of steps
      94, 97 and 98 that were run against it (see Numbers). With the
      integer 2 for the new generation `again` passes for the copy
      too. So this one needs a node that starts again, and the
      integer a new VM gives.
    * step 97's copy that takes a stream of any generation: held finds
      it (in some runs the old b's member stays on a: those are the
      runs in which the record is taken after the new hello), and
      held_registers too.

  ## Real nodes

  As in step 98 (`-connect_all false` on three nodes; an anti-entropy
  interval of five minutes, so that no turn is in a run). Stopping a
  node and starting it takes a second or two and nothing in the model:
  the clocks of the clients stand still for that long
  (Fix.GroupNodeRestartPeer). A busy shard is one that is suspended
  (`:erlang.suspend_process/1`). Registrations have the times of the
  nodes' clocks. In `apart_registers` a registers 400 ms before b, so
  a's registration is the earlier one on the real nodes as in the
  model. In `registers_on_a` and `held_registers` it is the later one
  on the real nodes where the model has it the earlier one (the harder
  case): there a's registration is made after b's by what the scenario
  is (after b has stopped; behind a shard that is busy), and only a
  clock of a that is behind b's would give it the earlier time. The
  harness does not set a node's clock.

  ## Not checked

  What steps 94 and 98 list (leases, snapshots, more than one shard a
  node, named clusters, subscribers, a resolver, requests on two nodes
  at one moment, a busy link), and: `:behind`, where b's join, the
  stop, the start and the link are at one moment and the scheduler
  alone keeps a's shard behind (no end in 23 minutes; `:held` is the
  same with a shard that is busy); a shard of a that is started again
  while b is away (step 102 has it); a
  node that stops in a shutdown (the model's stop is a halt, and so is
  `:peer.stop/1`); a node that stops twice; anti-entropy turns after a
  restart except in one search.

  ## Numbers

  Distinct states, states generated and seconds of TLC (one run each,
  four workers, on a machine that ran other searches too):

      stops                        1 064        2 698     10
      stops_mid_join               1 775        5 230     11   two outcomes
      again                       16 914       74 621     25
      registers_on_a              15 866       72 385     25
      held                        17 922       80 899     31
      joins_before_shard           9 823       37 190     18   two outcomes
      registers_again             15 876       72 400     40   :slow from here
      apart_registers             30 712      157 307     43
      apart                       56 544      303 914     86
      parted                      57 111      305 153     64
      three_line                  77 494      338 374    110
      joins_at_once              232 714    1 164 742    321
      three                      255 233    1 106 065    575   16 timers
      held_registers             349 486    1 898 732    555
      joins_before_shard_quick    10 396       38 628     17   not exhaustive

  The copies: 1 061 (keeps the rows, found by stops), 5 431 (keeps the
  generation, found by again), 57 111 (the same on parted: passes),
  16 914 (the same on again with the integers 1 and 2: passes), 23 636
  (any generation, found by held, 58 s), 421 472 and 2 256 784
  generated (any generation, found by held_registers, 894 s). The
  tests of the copies assert the verdict and the property, and run
  with `observe: false`: with the outcomes collected a counterexample
  is followed by a second search, and held_registers took 1 289 s for
  the two (and on a later, busier day 1 183 s for the first and no end
  of the second within the 1 500 s of the test).

  The copy that keeps the generation against scenarios of the earlier
  steps, run once from copies of their test files with the copy as the
  code (not kept): step 94's "a join on each side, parted" (65 423),
  "a member gone while parted" (38 552), "a member dies while parted"
  (35 624) and "the key on both sides, parted" (95 880), step 97's
  "settled" (7 703), step 98's `link_goes` (102 521) and
  `line_link_goes` (17 842). All passed with the numbers of states of
  the code.

  The default set (six searches, two copies, fourteen runs on real
  nodes) took 306 s.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ThreeNodes, TwoNodes, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_500_000
  @compile {:no_warn_undefined,
            [
              Fix.GroupEts,
              Fix.GroupRestart,
              Fix.GroupNodeRestart,
              Fix.GroupNodeRestartPeer,
              Fix.GroupNodeRestartProps,
              Fix.GroupNodeRestartSteps
            ]}

  @files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_restart.ex",
    "test/fixtures/group_node_restart.ex"
  ]
  @steps "test/fixtures/group_node_restart_steps.ex"
  @props Fix.GroupNodeRestartProps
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
      Path.join(System.tmp_dir!(), "gla_group_node_restart_#{System.unique_integer([:positive])}")

    peer_files = [
      "test/fixtures/group_peer_run.ex",
      @steps,
      "test/fixtures/group_node_restart_peer.ex"
    ]

    :ok = TwoNodes.compile(dir, peer_files)
    :ok = ThreeNodes.compile(dir, [])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, ebin: ebin, dir: dir}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP101_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  # The scenario `name` of Fix.GroupNodeRestartSteps: the clients :acl
  # and :bcl (and :ccl) of Fix.GroupNodeRestart.client/3, one on each
  # node, and :bcl2, the client of the node b when it has started
  # again. Each starts the shard of its node.
  #
  # `law:` the function of Fix.GroupNodeRestartProps that says what the
  # clients answered (by default the one of the scenario's name; nil:
  # none). `counters:` the integers of the generations of the old b and
  # of the new one. `spawns:` the processes a client starts beside its
  # shard. `timers:` how many timers may fire (the shards' delayed
  # acknowledgements; the anti-entropy timer is held). `observe: false`:
  # what the clients answered is not collected, for a test that asserts
  # the verdict only (with it a counterexample is followed by a second
  # search, for the outcomes).
  defp model(name, ebin, opts \\ []) do
    {law, opts} = Keyword.pop(opts, :law, name)
    {tag, opts} = Keyword.pop(opts, :tag, "")
    {counters, opts} = Keyword.pop(opts, :counters, {1, 1})
    {spawns, opts} = Keyword.pop(opts, :spawns, 0)
    {timers, opts} = Keyword.pop(opts, :timers, 8)
    {observe, opts} = Keyword.pop(opts, :observe, true)
    {links, auto, steps} = Fix.GroupNodeRestartSteps.steps(name, counters)
    {first, [b2_steps]} = Enum.split(steps, -1)
    names = Enum.take([:a, :b, :c], length(first))
    procs = Enum.map(names, &:"#{&1}cl")
    clients = List.to_tuple(Enum.map(procs, &{:pid, &1}))

    report(
      "#{name}#{tag}",
      Check.run(
        Map.merge(
          %{
            name: "group_node_restart_#{name}#{tag}",
            ebin: [ebin],
            files: @files,
            modules: @modules,
            clients:
              for {me, proc, steps} <- Enum.zip([names, procs, first]) do
                {proc, {Fix.GroupNodeRestart, :client, [me, clients, steps]}}
              end,
            nodes: Enum.zip(names, Enum.map(procs, &[&1])),
            links: links,
            auto_connect: auto,
            restart: [b: [bcl2: {Fix.GroupNodeRestart, :client, [:b2, clients, b2_steps]}]],
            keep_alive: procs ++ [:bcl2],
            stubs: Map.merge(Fix.GroupEts.stubs(), Fix.GroupRestart.stubs()),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            observe: observe && {@props, :answers},
            finally: if(law, do: [{@props, law}], else: []),
            bounds: %{
              max_mailbox: 8,
              min_int: -10_000_000,
              max_int: 10_000_000,
              max_spawns: length(names) + 1 + spawns,
              max_stack: 32,
              max_timer_fires: timers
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

  # {name, the options of model/3}: seconds of TLC, the default set
  # (`:no_stale_incarnation`, step 107: at the end no shard has, in its
  # state or in a row of its tables, the pid of a process of the node as
  # it was before it stopped. The same states as without the check.)
  @quick [
    stops: [checks: [:no_stale_incarnation]],
    again: [checks: [:no_stale_incarnation]],
    registers_on_a: [checks: [:no_stale_incarnation]],
    held: [checks: [:no_stale_incarnation]]
  ]
  # ... and minutes
  @slow [
    registers_again: [],
    apart: [],
    apart_registers: [],
    joins_at_once: [],
    held_registers: [spawns: 1],
    three_line: [],
    three: [timers: 16]
  ]

  describe "one outcome in the model" do
    for {name, opts} <- @quick do
      @tag scenario: name
      test "#{name}", %{ebin: ebin} do
        r = model(unquote(name), ebin, unquote(opts))
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert r.terminals == [@props.expected(unquote(name))]
      end
    end

    for {name, opts} <- @slow do
      @tag :slow
      @tag scenario: name
      test "#{name}", %{ebin: ebin} do
        r = model(unquote(name), ebin, unquote(opts))
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert r.terminals == [@props.expected(unquote(name))]
      end
    end

    # (No test of `:behind`, where b's join, the stop, the start and the
    # link are all at one moment and a's shard is behind by the
    # scheduler's choice: the search did not end in 23 minutes. `:held`
    # has a shard that is behind because it is busy. The steps are in
    # the fixtures.)
  end

  # (No real nodes for this one: a stop has no moment there that the
  # steps of a scenario can place.)
  @tag scenario: :stops_mid_join
  test "a node stopped at any moment of a join: answered or not, and not on a", %{ebin: ebin} do
    r = model(:stops_mid_join, ebin)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert Enum.sort(r.terminals) == Enum.sort(@props.outcomes(:stops_mid_join))
  end

  # The new shard asks a's when it starts, and a's answers: a handshake
  # with one end, as when the shards were formed. A join made then is in
  # heads that a's shard has before the new shard's hello, and drops
  # (step 94's early join; there is no generation of the old b on a to
  # be in the way: `stops` reads that it is gone).
  describe "a join at the moment the shard starts on a node that has its link" do
    @tag scenario: :joins_before_shard
    test "is on the other node, or not yet", %{ebin: ebin} do
      r = model(:joins_before_shard, ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert Enum.sort(r.terminals) == Enum.sort(@props.outcomes(:joins_before_shard))
    end

    # one turn of each shard (then the timers are started again, and the
    # search ends where a third turn would be: not exhaustive)
    @tag :slow
    @tag scenario: :joins_before_shard_quick
    test "... and is there after an anti-entropy turn", %{ebin: ebin} do
      r = model(:joins_before_shard_quick, ebin, law: nil, tag: "_held")
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert length(r.terminals) == 2

      r = model(:joins_before_shard_quick, ebin, timer_budgets: %{"replica.ex:3599" => 2})
      assert r.kind == :pass and not r.exhaustive, Check.format(r)
      assert length(r.terminals) == 1
    end
  end

  # That the laws can fail: copies of the checkout with one change. (A
  # change before replica.ex:3599 keeps the number of lines: the
  # anti-entropy timer is held by its line.)
  describe "a mutant of Group.Replica" do
    # replica.ex:1368, in `handle_info({:nodedown, node}, state)`: the
    # members and registrations of the node that is gone are not taken
    # out of the tables (its claims are). a still lists b's member.
    @tag mutant: :no_purge
    test "the rows of a node that is gone are kept: found by the stop", _ctx do
      r = model(:stops, keeps_rows(), tag: "_mutant", observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupNodeRestartProps.stops/1"
    end

    # The same copy with no law of the scenario at all: the rows that are
    # kept are rows with the pids of b's processes, and b has stopped
    # (`checks: [:no_stale_incarnation]`, step 107). The tables are the
    # shard's own ETS tables, which `:no_dead_pids_in_state` does not
    # look at.
    @tag mutant: :no_purge_check
    test "... and by the check :no_stale_incarnation, with no law", _ctx do
      opts = [tag: "_mutant_check", law: nil, observe: false]
      r = model(:stops, keeps_rows(), opts ++ [checks: [:no_stale_incarnation]])
      assert {r.kind, r.property} == {:counterexample, "no_stale_incarnation"}, Check.format(r)

      r = model(:stops, keeps_rows(), opts ++ [checks: [:no_dead_pids_in_state]])
      assert r.kind == :pass, Check.format(r)
    end

    # replica.ex:1404, the last thing a shard does when a node is gone:
    # what it has of the node's authority (its generation) is not
    # deleted. A node that has started again has another generation,
    # and that is "newer" only by an integer that starts again with the
    # VM (`WireProtocol.generation_newer?/2`): with the integer the old
    # one had, the new shard's hello is taken for a stale one, and a's
    # shard never has the new shard as its peer.
    @tag mutant: :keeps_authority
    test "the generation of a node that is gone is kept: found by the restart", _ctx do
      r = model(:again, keeps_authority(), tag: "_mutant", observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupNodeRestartProps.again/1"
    end

    # A node that comes back from a partition has the generation it
    # had: the copy does what the code does (the same outcome, and the
    # same number of states). With a greater integer for the new
    # generation it does too. The laws of a partition do not find this
    # copy; a node that starts again, with the integer a new VM gives
    # it, does.
    @tag :slow
    @tag mutant: :keeps_authority_passes
    test "... and not by a partition, nor with a greater integer", %{ebin: ebin} do
      r = model(:parted, ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [@props.expected(:parted)]
      states = r.stats.distinct

      r = model(:parted, keeps_authority(), tag: "_mutant")
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [@props.expected(:parted)]
      assert r.stats.distinct == states

      r = model(:again, keeps_authority(), counters: {1, 2}, tag: "_mutant_newer")
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [@props.expected(:again)]
    end

    # step 97's mutant (replica.ex:4129, `valid_remote_stream?/3`): a
    # stream's generation is not compared with the one the shard has of
    # its node. The join of the old b that a's shard takes after the
    # new shard's hello is applied, and stays.
    @tag :slow
    @tag mutant: :any_generation
    test "a stream of any generation is taken: found by the shard that was busy", _ctx do
      r = model(:held, any_generation(), tag: "_mutant", observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupNodeRestartProps.held/1"
    end

    # ... and with it the registration of the old b, taken after the
    # new shard's hello, is decided against the registration of a's
    # process.
    # (minutes of TLC)
    @tag :slow
    @tag mutant: :any_generation_registers
    test "... and a registration of the old b is decided against a live one", _ctx do
      r = model(:held_registers, any_generation(), spawns: 1, tag: "_mutant", observe: false)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupNodeRestartProps.held_registers/1"
    end
  end

  # Step 103: `WireProtocol.new_generation/0` as it is in the checkout,
  # `{System.unique_integer([:monotonic, :positive]), make_ref()}`, with
  # the model's unique integers (one count for each node, from the start
  # when the node starts again). The tests above give the integers by
  # hand (1 and 1); here nothing says what they are.
  describe "the generation is the code's own" do
    @tag scenario: :again
    @tag generation: :own
    test "a node that starts again: one outcome", %{ebin: ebin} do
      r = model(:again, ebin, stubs: own_generation(), tag: "_own")
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [@props.expected(:again)]
    end

    @tag mutant: :keeps_authority
    @tag generation: :own
    test "the generation of a node that is gone is kept: found by the restart", _ctx do
      r =
        model(:again, keeps_authority(),
          stubs: own_generation(),
          tag: "_own_mutant",
          observe: false
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupNodeRestartProps.again/1"
    end
  end

  # Step 106: the same two with a random search (40 runs of at most 600
  # steps, one worker, a seed). The copy is found; the code as it is
  # gives "no violation found", which is no pass.
  describe "a random search" do
    @tag :slow
    @tag random: :mutant
    test "finds the generation that is kept", _ctx do
      r =
        model(:again, keeps_authority(),
          search: {:random, runs: 40, depth: 600, seed: 1},
          workers: 1,
          tag: "_random_mutant",
          observe: false
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupNodeRestartProps.again/1"
    end

    @tag :slow
    @tag random: :code
    test "finds nothing in the code as it is, and does not call that a pass", %{ebin: ebin} do
      r =
        model(:again, ebin,
          search: {:random, runs: 40, depth: 600, seed: 1},
          workers: 1,
          tag: "_random",
          observe: false
        )

      assert r.kind == :no_violation_found, Check.format(r)
      refute r.exhaustive
    end
  end

  defp own_generation do
    Fix.GroupEts.stubs()
    |> Map.merge(Fix.GroupRestart.stubs())
    |> Map.delete({Group.Replica.WireProtocol, :new_generation, 0})
  end

  defp keeps_rows do
    mutant(
      "mutant-nodedown-keeps-rows",
      "    {purged_reg, purged_pg} = Data.purge_node(name, shard, dead_node)\n",
      "    {purged_reg, purged_pg} = {[], []}\n"
    )
  end

  defp keeps_authority do
    mutant(
      "mutant-nodedown-keeps-authority",
      "    Data.delete_remote_replica_info(name, shard, dead_node)\n",
      "    _ = Data.remote_generation(name, dead_node)\n"
    )
  end

  defp any_generation do
    mutant(
      "mutant-any-generation-stream",
      """
              WireProtocol.stream_generation(stream_id) ==
                Data.remote_generation(state.name, source_node) and
              WireProtocol.stream_epoch(stream_id) ==
                Data.remote_cluster_epoch(state.name, source_node, cluster) and
      """,
      ""
    )
  end

  defp mutant(name, from, to) do
    Upstream.patched_ebin(:group, name, fn dir ->
      path = Path.join(dir, "lib/group/replica.ex")
      source = File.read!(path)
      [_before, _after] = String.split(source, from)
      File.write!(path, String.replace(source, from, to))
    end)
  end

  # two real nodes do the steps of the scenario
  defp nodes(name, dir) do
    File.rm(Path.join(dir, "timeline"))

    TwoNodes.run(dir, Fix.GroupNodeRestartPeer, :"#{name}_a", :"#{name}_b",
      restart: [right: :"#{name}_b2"]
    )
  end

  # three real nodes
  defp nodes3(name, dir) do
    {links, auto, _steps} = Fix.GroupNodeRestartSteps.steps(name)
    File.rm(Path.join(dir, "timeline"))

    ThreeNodes.run(dir, Fix.GroupNodeRestartPeer, [:"#{name}_a", :"#{name}_b", :"#{name}_c"],
      links: links,
      auto_connect: auto,
      restart: [b: :"#{name}_b2"]
    )
  end

  # The outcome of the real nodes is one the model has. If it is not,
  # the failure says when each client started its clock and every moment
  # of a client that came more than 150 ms after it was due (a step
  # before it took longer than the time to it, as under load): with
  # those, the real run did not follow the scenario's timeline, and the
  # difference is about that run, not about the model. Such a run is
  # done again, twice at most; a run that kept to the timeline and
  # differs fails at once.
  defp real_outcome(dir, run, ok?, expected, tries \\ 3) do
    result = run.()
    {starts, late} = timeline(dir)

    cond do
      ok?.(result) ->
        :ok

      late != [] and tries > 1 ->
        real_outcome(dir, run, ok?, expected, tries - 1)

      true ->
        first = starts |> Enum.map(&elem(&1, 1)) |> Enum.min(fn -> 0 end)

        flunk("""
        the real nodes ended with
          #{inspect(result)}
        the model with
          #{inspect(expected)}
        clocks started (ms after the first): #{inspect(for {who, at} <- starts, do: {who, at - first})}
        #{if late == [], do: "every moment came when it was due", else: "moments that came late (node, moment, ms late): " <> Enum.join(late, "; ") <> "\n(the run did not follow the scenario's timeline, in none of three runs)"}
        """)
    end
  end

  defp timeline(dir) do
    notes =
      case File.read(Path.join(dir, "timeline")) do
        {:ok, text} -> text
        _ -> ""
      end

    lines = String.split(notes, "\n")

    starts =
      for "start " <> rest <- lines,
          [who, at] = String.split(rest),
          do: {who, String.to_integer(at)}

    {starts, for("late " <> _ = line <- lines, do: line)}
  end

  describe "real nodes show the model's outcome" do
    for name <-
          [:stops, :again, :registers_again, :registers_on_a, :apart, :apart_registers] ++
            [:joins_at_once, :held, :held_registers, :parted] do
      @tag real: name
      test "#{name}", %{dir: dir} do
        expected = @props.expected(unquote(name))
        real_outcome(dir, fn -> nodes(unquote(name), dir) end, &(&1 == expected), expected)
      end
    end

    for name <- [:three, :three_line] do
      @tag real: name
      test "#{name}", %{dir: dir} do
        expected = @props.expected(unquote(name))
        real_outcome(dir, fn -> nodes3(unquote(name), dir) end, &(&1 == expected), expected)
      end
    end

    @tag real: :joins_before_shard
    test "joins_before_shard: one of the two", %{dir: dir} do
      outcomes = @props.outcomes(:joins_before_shard)
      run = fn -> nodes(:joins_before_shard, dir) end
      real_outcome(dir, run, &(&1 in outcomes), {:one_of, outcomes})
    end

    # `WireProtocol.new_generation/0` is `{System.unique_integer([:monotonic,
    # :positive]), make_ref()}`, and the integer starts again with the
    # VM: the generation of the node that has started again is not
    # "newer" (`generation_newer?/2`) than the one it had. The model's
    # scenarios have 1 and 1.
    @tag real: :generation
    test "the integer of the generation of a node that has started again", %{dir: dir} do
      assert {{:ok, []}, {:ok, [old]}, {:ok, [new]}} =
               TwoNodes.run(dir, Fix.GroupNodeRestartPeer, :generation_a, :generation_b,
                 restart: [right: :generation_b2]
               )

      assert is_integer(old) and is_integer(new) and new <= old
    end

    # (Real nodes only: the shards of the model notify nobody.)
    @tag real: :events
    test "what a process that monitors the group is sent when a node stops", %{dir: dir} do
      assert TwoNodes.run(dir, Fix.GroupNodeRestartPeer, :events_a, :events_b) ==
               {{:ok,
                 [
                   [{:joined, "room", :b, nil}, {:registered, "k", :b, nil}],
                   [{:left, "room", :b, :nodedown}, {:unregistered, "k", :b, :nodedown}],
                   {[], 0, nil, []}
                 ]}, {:ok, [:ok, :ok]}}
    end
  end
end
