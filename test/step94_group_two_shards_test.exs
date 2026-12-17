defmodule GlaPlus.Step94GroupTwoShardsTest do
  @moduledoc """
  phoenixframework/group (054b6cc, unmodified; see step 90): the
  replication between two shards of `Group.Replica`, one on each node of
  a two-node scenario. Step 90 checked one shard alone.

  What runs. On each node a `Fix.GroupShard` (test/fixtures/group_run.ex):
  `Group.Replica.Data.init/1` and `Group.Replica.init/1` in one process,
  which so owns the tables of its node, and `Group.Replica.handle_info/2`
  for every message. A client on a node sends its shard the requests
  `Group.join/3`, `leave/2` and `register/3` send (`Replica.local_request/3`,
  with itself as the member) and reads both shards' tables
  (test/fixtures/group_two.ex). The nodes are connected at the start;
  `Node.disconnect/1` and `Node.connect/1` part and heal them, and the
  shards hear of it through the model's `:net_kernel.monitor_nodes/1`.
  The clock is `:quiet` (time passes only when no process can take a
  step), so "after 1000 ms" is "when everything that was going to happen
  has happened", and the clients' sleeps put their steps in an order.

  What was checked, each exhaustively within the bounds (a mailbox of 8),
  with two laws on every run that ends. One says that at the end both
  shards read the same (`GlaPlus.Laws.converges/3` of what each client
  read last, see `pair/5`; `Fix.GroupTwoProps.both_read_the_same/1` where a
  scenario gives its own laws). It
  holds when both shards lost a member, so the other, one for each
  scenario (`join/1`, `join_and_leave/1`, ...), says what every client
  was answered and what it read each time, the reads before the end
  too: in these scenarios that is known beforehand. In what is read a
  process has a name (:l, :r the clients, :m a member one of them
  started).

    * the shards find each other (peer_connect, replica_hello,
      peer_connect_ack, heads) and are quiet;
    * a join on one side; a join and a leave; a join on each side at the
      same time; a member that is killed;
    * the same key registered on both sides at the same time: one owner,
      the same on both sides, and the other client was refused
      (`{:error, :taken}`) or sent the exit signal
      `{:group_registry_conflict, "k", meta}`;
    * the same key registered on both sides of a partition: after the
      heal the registration with the later time (the right shard's) is
      the one on both sides. The left client, which traps exits, has the
      signal, is alive and is registered nowhere: what step 90 saw on
      real nodes;
    * the same with equal times on the two nodes, where the pids decide
      (see "with equal times" below): the client with the greater pid
      is the owner on both sides, the other one's claim is on neither,
      and it was refused or sent the signal. Each with the clients
      declared in both orders, the parted one also with the sides
      exchanged. Two real nodes with a clock that stands do the same;
    * parted and healed: a join on each side while parted; a member from
      before the partition, which the other side does not list while
      parted and lists again after the heal; a member that dies while
      parted.

  No run of the unmodified code ends with the two sides apart, with one
  exception that is the design: a join made before the peer has this
  shard's hello. The heads that carry it can reach the peer before the
  hello does; the peer drops them, and has the member when the origin's
  next anti-entropy turn sends the heads again (with that timer held:
  never). Two real nodes show the same, with the peer's shard suspended
  to get that order: the member is listed on the other node after
  `replicated_anti_entropy_interval`, not before.

  Copies of the code with one change, to see the laws fail: a shard
  prefers its own node's claim (two owners at the end); one shard
  decides equal times the other way (two owners); a join that no shard
  keeps and a leave that no shard does, each answered :ok. In the last
  two the shards agree in every run, so the first law holds (it is run
  alone, and passes), and the second one fails.

  What is replaced, and what that leaves out
  (`Fix.GroupTwo.stubs/0`, `Fix.GroupStub.stubs/0`,
  `Fix.GroupPrune.stubs/0`):

    * `take_priority_control_turn/2` is written in one clause
      (`Fix.GroupTwo.priority_turn/2`): the same fifteen kinds of message
      are taken before the others, by one `receive` with a guard instead
      of fifteen clauses. That was needed when these were written
      (with the original the module was 81 MB and TLC ran out of 7 GB
      reading it) and is not any more: "the priority turn unmodified"
      below runs the fifteen clauses, with the same states. Step 90's
      `in_order/0`, which made a shard take one message a turn, is used
      by one test only, for the comparison: the shard's own turns
      (priority messages, batches of local requests and of DOWNs,
      deferred frames) are the code's.
    * `:erlang.send_nosuspend/3` is a send when the node is connected and
      `false` when not. The distribution buffer is never busy, so nothing
      is dropped for that reason and the paths for `:busy`
      (`send_replica_repair_records/3`, the retries) are not taken.
    * The clocks. `System.monotonic_time/1` is 0: no lease ends, no
      hello is repeated after its 5 s, a peer is never silent.
      `System.system_time/0` is 1 on the left node and 2 on the right:
      of two registrations the right one is the later, always. (In the
      scenarios with equal times it is 1 on both.) The anti-entropy
      timer is held
      (`timer_budgets`), except where a test lets it fire: what passes
      does so without a repair by anti-entropy.
    * `Process.info(self(), :message_queue_len)` is 0 (frames are
      deferred above 64 waiting messages), `:erlang.external_size/1` is
      64 (a batch of heads is cut at 64 000 bytes), `:erlang.phash2/2` is
      0 (one shard).
    * `GenServer.call/3` to `Group.Replica.Data` is `Data.handle_call/3`
      in the shard. There is one shard on a node, so nothing else calls
      Data; what is left out is Data as a process that outlives a shard.
    * Nobody subscribes or monitors (`lookup_subscribers/3`,
      `notify_monitors/2`), nothing is logged.
    * A shard starts with empty tables (no replay, no repair of a
      journal, no rebuilt monitors), in the default cluster, with a
      generation that never changes.
    * Stubs that raise when reached, so that a pass says they were not:
      snapshots (`send_replica_snapshot/4`, the staging of chunks),
      named clusters (`do_cluster_connect`, `do_cluster_disconnect`,
      closed and superseded epochs), a changed generation
      (`maybe_purge_remote_generation/4`), the end of a lease
      (`expire_replica_peer/2`), receive and send buffers that are not
      empty between callbacks (the flush intervals are 0), and
      `resolve_replicated_registry_conflict/10`: a conflict is decided
      among the claims (`reconcile_registry_projection/5`), also after a
      partition.

  So not checked: a busy link, a journal that was pruned (snapshots), a
  shard or a node that restarts (a new generation), leases, more than
  one shard, named clusters, subscribers, a conflict resolver of one's
  own (`:resolve_registry_conflict`), and clocks that differ by less
  than the time between two registrations in another way than "the
  right one is ahead" or "equal".

  The model: named ETS tables and persistent terms are a node's own, so
  the two shards have their thirty tables of the same names each, as on
  two nodes. Two defects of the translation were in the way and are
  mended (test/step94_translation_fixes_test.exs).

  A pass is for one scenario and its bounds. A scenario is a module of
  21 MB and 9 to 30 s of translation; TLC with four workers (distinct
  states, time, on a machine that was very busy, so the times say
  little more than which are long):

      the shards find each other            3 830     29 s
      the same, one message a turn          2 562     31 s   (16 MB)
      a join                                4 391     30 s
      a join and a leave                    5 222     28 s
      a member is killed                    5 624     39 s
      a join on each side                  60 496    136 s
      an early join, anti-entropy held     66 905    330 s   (found; two runs)
      an early join, two turns of it       75 457    214 s   (not exhaustive)
      the key on both sides, connected    155 523    493 s
      the key on both sides, parted        95 880    229 s
      equal times, connected              155 523    343 s   (left declared first)
                                          155 505    452 s   (right declared first)
      equal times, parted                  95 880    220 s   (left first; left declared first)
                                           95 862    283 s   (left first; right declared first)
                                           95 880    298 s   (right first; left declared first)
                                           95 862    222 s   (right first; right declared first)
      a join on each side, parted          65 423    290 s
      a member gone while parted           38 552    167 s
      a member dies while parted           35 624    135 s
      mutant: its own node's claim first   84 236    406 s   (found; two runs)
      mutant: equal times, one side        84 236    494 s   (found; two runs)
      mutant: a join nobody keeps           4 391     22 s   (agreement: pass)
                                            4 391     44 s   (found; two runs)
      mutant: a leave nobody does           5 222     40 s   (agreement: pass)
                                            5 222     60 s   (found; two runs)

  The mailbox bound of 4 was too small (the left shard, during the
  hellos with a join). Without the one-clause priority turn that was a
  module of 81 MB after 23 s of translation, and TLC out of memory (a
  heap of 7 GB) in the semantic processing of it after 14 minutes.

  Since step 95 (a recursive function with steps that is not called
  last, and a function without steps that cannot be an operator, are
  process code written once: test/step95_shared_calls_test.exs) a
  scenario is a module of 8 MB with either priority turn, 4 s of
  translation, and the join is 11 s of TLC. The fifteen clauses and the
  one clause give the same search: 4 391 distinct states of 17 793 for
  the join, 128 307 of 800 413 for the key registered on both sides.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_400_000
  @compile {:no_warn_undefined,
            [
              Fix.GroupEts,
              Fix.GroupPeerRun,
              Fix.GroupPrune,
              Fix.GroupStub,
              Fix.GroupTwo,
              Fix.GroupTwoProps
            ]}

  @files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex"
  ]
  @props Fix.GroupTwoProps

  setup_all do
    ebin = Upstream.ebin(:group)
    Logger.configure(level: :none)
    Enum.each(@files, &Loader.compile_file/1)
    {:ok, ebin: ebin}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP94_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  defp two(name, ebin, clients, opts) do
    {stubs, opts} = Keyword.pop(opts, :stubs, %{})
    {left, opts} = Keyword.pop(opts, :left, [])
    {right, opts} = Keyword.pop(opts, :right, [])
    {in_order, opts} = Keyword.pop(opts, :in_order, :turns)
    {unstub, opts} = Keyword.pop(opts, :unstub, [])
    # what `System.system_time/0` is on the left node and on the right
    {{ltime, rtime}, opts} = Keyword.pop(opts, :times, {1, 2})

    report(
      name,
      Check.run(
        Map.merge(
          %{
            name: "group_two_#{name}",
            ebin: [ebin],
            files: @files,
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
            servers: [lshard: {Fix.GroupTwoShard, ltime}, rshard: {Fix.GroupTwoShard, rtime}],
            clients: clients,
            nodes: [left: [:lshard | left], right: [:rshard | right]],
            keep_alive: Keyword.keys(clients),
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupTwo.stubs())
              |> Map.merge(Fix.GroupPrune.stubs())
              |> Map.merge(
                case in_order do
                  true -> Fix.GroupPrune.in_order()
                  false -> %{}
                  :turns -> Fix.GroupTwo.turns()
                end
              )
              |> Map.merge(stubs)
              |> Map.drop(unstub),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            observe: {@props, :outcome},
            bounds: %{max_mailbox: 8, min_int: -10_000_000, max_int: 10_000_000, max_spawns: 1},
            timeout: 1300,
            workers: 4,
            translate_timeout: 400
          },
          Map.new(opts)
        )
      )
    )
  end

  describe "two shards, connected" do
    test "they find each other and are quiet", %{ebin: ebin} do
      r =
        two("hello", ebin, [obs: {Fix.GroupTwo, :watch, [{:pid, :lshard}, {:pid, :rshard}]}],
          left: [:obs],
          finally: [{@props, :each_knows_the_other}, {@props, :nothing}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "the same with one message a turn (Fix.GroupPrune.in_order/0)", %{ebin: ebin} do
      r =
        two(
          "hello_in_order",
          ebin,
          [obs: {Fix.GroupTwo, :watch, [{:pid, :lshard}, {:pid, :rshard}]}],
          left: [:obs],
          in_order: true,
          finally: [{@props, :each_knows_the_other}, {@props, :nothing}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "a join on the left is read on the right", %{ebin: ebin} do
      r = pair("join", ebin, [:quiet, {:join, "room"}, :quiet, :read], nil, law: :join)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{{:ok, [:ok, {{[:l], nil}, {[:l], nil}}]}, nil}]
    end

    # A join made before the shards know each other is in the heads the
    # left shard sends when it has the right one's hello. Its own hello
    # can be behind those heads (it answers the right shard's
    # peer_connect_ack, which it takes after the hello): the right shard
    # then drops the heads of a peer it has no authority for, and has
    # the member only when the left shard's next anti-entropy turn sends
    # the heads again. So with that timer held the two differ at the end
    # of some runs, and with a turn of it in no run that was explored.
    # (minutes of TLC)
    @tag :slow
    test "a join while the shards find each other: there after anti-entropy", %{ebin: ebin} do
      r = pair("join_early_held", ebin, [{:join, "room"}, :quiet, :read], nil, [])
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "GlaPlus.Laws.Distributed.converges/4"

      r =
        pair("join_early", ebin, [{:join, "room"}, {:sleep, 1500}, :read], nil,
          timer_budgets: %{"replica.ex:3599" => 2},
          law: :join
        )

      # (the two turns of the timer are used and it is started again: the
      # search ends where a third turn would be, so it is not exhaustive)
      assert r.kind == :pass and not r.exhaustive, Check.format(r)
      assert r.terminals == [{{:ok, [:ok, {{[:l], nil}, {[:l], nil}}]}, nil}]
    end

    test "a join and a leave", %{ebin: ebin} do
      steps = [:quiet, {:join, "room"}, :quiet, :read, {:leave, "room"}, :quiet, :read]
      r = pair("leave", ebin, steps, nil, law: :join_and_leave)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    # Step 123. The shards send to `{shard, node}`, a signal that the
    # other node looks up when it arrives; from step 119 to step 122 a
    # run with one was checked again with the steps apart. The steps of
    # a node together (`node_steps: :together`): the same verdict and the
    # same ends of runs, in fewer states (docs/STEP41.md, step 123, has
    # the counts of the other scenarios).
    test "a join and a leave with the steps of a node together: the same ends", %{ebin: ebin} do
      steps = [:quiet, {:join, "room"}, :quiet, :read, {:leave, "room"}, :quiet, :read]
      apart = pair("leave_steps_apart", ebin, steps, nil, law: :join_and_leave)

      together =
        pair("leave_steps_together", ebin, steps, nil,
          law: :join_and_leave,
          node_steps: :together
        )

      assert apart.kind == :pass and apart.exhaustive, Check.format(apart)
      assert together.stats[:node_steps_first] == nil, Check.format(together)
      assert Enum.any?(together.assumptions, &String.starts_with?(&1, "node_steps: :together"))
      assert together.kind == :pass and together.exhaustive, Check.format(together)
      assert Enum.sort(together.terminals) == Enum.sort(apart.terminals)
      assert together.stats.distinct * 4 < apart.stats.distinct * 3
    end

    # (minutes of TLC)
    @tag :slow
    test "a join on each side at once", %{ebin: ebin} do
      steps = [:quiet, {:join, "room"}, :quiet, :read]
      r = pair("join_both", ebin, steps, steps, law: :join_on_each_side)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "a member is killed: gone on both sides", %{ebin: ebin} do
      steps = [:quiet, {:member, "room"}, :quiet, :read, :kill, :quiet, :read]
      r = pair("death", ebin, steps, nil, expect_exit: [spawned1: :killed], law: :member_killed)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  # the left client registers at 1000, parted; the right one at 2000;
  # the heal is at 3000, the reads are at 4000
  defp parted_conflict do
    {[:trap, :quiet, :part, {:register, "k"}, {:sleep, 2000}, :heal, :quiet] ++ told(),
     [:trap, {:sleep, 2000}, {:register, "k"}, {:sleep, 2000}] ++ told()}
  end

  # both clients register at 1000, connected
  defp connected_conflict, do: [:trap, :quiet, {:register, "k"}, :quiet] ++ told()

  # the end of a client that registered "k": the exit signal it was sent,
  # whose claims both shards have, whom both shards name
  defp told, do: [:signal, :claims, :read]

  describe "the same key registered on both sides" do
    # (minutes of TLC)
    @tag :slow
    test "at once, connected: one owner, the other is told", %{ebin: ebin} do
      steps = connected_conflict()

      # the first to arrive keeps the key and the other is refused; or
      # both were registered, and the later one (the right shard's clock
      # is ahead) keeps it and the left one is sent the exit signal
      r =
        pair("conflict", ebin, steps, steps,
          finally: [{@props, :both_read_the_same}, {@props, :one_owner}],
          law: :connected_right_wins
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert length(r.terminals) == 3
    end

    # (minutes of TLC)
    @tag :slow
    test "while parted, then healed: one owner, the other is told", %{ebin: ebin} do
      {left, right} = parted_conflict()

      r =
        pair("conflict_parted", ebin, left, right,
          finally: [{@props, :both_read_the_same}, {@props, :one_owner}],
          law: :parted_right_wins
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      # one end: the right one keeps the key; the left one, which traps
      # exits, has the signal, is alive (it reads after it), is not
      # registered on either side and has no claim on either side
      owner = [{[:r], [:r]}, {{[], :r}, {[], :r}}]

      assert r.terminals == [
               {{:ok, [:ok, {:signal, {:group_registry_conflict, "k", %{}}}] ++ owner},
                {:ok, [:ok, :no_signal] ++ owner}}
             ]
    end
  end

  # The rule, replica.ex:6227 (`select_registry_claim_winner/4`, called by
  # `reconcile_registry_projection/5` with the claims of every origin):
  #
  #     claims
  #     |> Enum.filter(&registry_claim_current?(state, cluster, &1))
  #     |> Enum.max_by(
  #       fn {pid, meta, time, _origin, _generation, _epoch, _seq} ->
  #         registry_conflict_order_key(name, key, {pid, meta, time}, resolver)
  #       end,
  #       fn -> nil end
  #     )
  #
  # and replica.ex:6472, without a resolver:
  #
  #     defp registry_conflict_order_key(_name, _key, {pid, _meta, time}, nil), do: {time, pid}
  #
  # The greatest `{time, pid}` in the order of terms: the later time, and
  # of equal times the greater pid. Here `System.system_time/0` is 1 on
  # both nodes, so the pids decide. In the model a pid is greater than
  # another when its process is declared later (`PidRank`), so each
  # scenario is run with the clients declared in both orders: the right
  # client is the greater pid in one and the left client in the other.
  # The parted one is also run with the sides exchanged (the right client
  # parts the nodes, registers first and heals them).
  #
  # The law (`Fix.GroupTwoProps.parted_left_wins/1` and the like), on
  # every run: both shards name the client with the greater pid, both
  # have its claim and no other, and the other client was sent
  # `{:group_registry_conflict, "k", meta}` (connected: or was refused,
  # by a shard that had the first registration already; then the first
  # keeps the key, whichever pid it has).
  describe "the same key registered on both sides with equal times" do
    for {order, winner} <- [left_first: :right, right_first: :left] do
      # (minutes of TLC)
      @tag :slow
      @tag order: order, winner: winner
      test "at once, connected, #{order}: the greater pid (#{winner}) keeps it", ctx do
        %{ebin: ebin, order: order, winner: winner} = ctx
        steps = connected_conflict()

        r =
          pair("tie_#{order}", ebin, steps, steps,
            times: {1, 1},
            order: order,
            finally: [{@props, :both_read_the_same}, {@props, :one_owner}],
            law: :"connected_#{winner}_wins"
          )

        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert length(r.terminals) == 3
      end

      for first <- [:left, :right] do
        # (minutes of TLC)
        @tag :slow
        @tag order: order, winner: winner, first: first
        test "while parted, the #{first} one first, #{order}: the greater pid (#{winner}) keeps it",
             ctx do
          %{ebin: ebin, order: order, winner: winner, first: first} = ctx
          {early, late} = parted_conflict()
          {left, right} = if first == :left, do: {early, late}, else: {late, early}

          r =
            pair("tie_parted_#{first}_#{order}", ebin, left, right,
              times: {1, 1},
              order: order,
              finally: [{@props, :both_read_the_same}, {@props, :one_owner}],
              law: :"parted_#{winner}_wins"
            )

          assert r.kind == :pass and r.exhaustive, Check.format(r)
          assert length(r.terminals) == 1
        end
      end
    end
  end

  # `take_priority_control_turn/2` as it is written, with its fifteen
  # clauses (`in_order: false`: no `Fix.GroupTwo.turns/0`). Each clause
  # calls `handle_info/2` and then the turn again; a recursive function
  # with steps that is not called last is process code written once
  # (effect_loop/4), so the fifteen calls are fifteen calls.
  describe "the priority turn unmodified" do
    test "a join on the left is read on the right", %{ebin: ebin} do
      r =
        pair("join_original", ebin, [:quiet, {:join, "room"}, :quiet, :read], nil,
          in_order: false,
          law: :join
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{{:ok, [:ok, {{[:l], nil}, {[:l], nil}}]}, nil}]
      assert r.stats.code_bytes < 25_000_000

      if System.get_env("GLA_STEP94_PRINT"),
        do: IO.puts("join_original: #{inspect(r.stats)}")
    end

    # (minutes of TLC)
    @tag :slow
    test "the same key on both sides at once, connected", %{ebin: ebin} do
      steps = connected_conflict()

      r =
        pair("conflict_original", ebin, steps, steps,
          in_order: false,
          finally: [{@props, :both_read_the_same}, {@props, :one_owner}],
          law: :connected_right_wins
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert length(r.terminals) == 3
    end
  end

  # That the properties can fail: copies of the checkout with one change.
  describe "a mutant of Group.Replica" do
    # data.ex:1629, in `pg_insert_many/3` (every join, a shard's own and
    # a replicated one, comes to it): the rows are not put into the table
    # the members are read from. A join is answered :ok and no shard has
    # the member. The two shards agree, so `both_read_the_same/1` holds
    # in every run: the law that failed to see it. `join/1`, which says
    # what is read, does not hold.
    test "a join that neither shard keeps: they agree, and what is read is wrong", _ctx do
      ebin =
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

      steps = [:quiet, {:join, "room"}, :quiet, :read]
      r = pair("mutant_join_agree", ebin, steps, nil)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{{:ok, [:ok, {{[], nil}, {[], nil}}]}, nil}]

      r = pair("mutant_join", ebin, steps, nil, law: :join)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupTwoProps.join/1"
    end

    # data.ex:1676, in `pg_delete_many/3` (every leave comes to it): the
    # row is looked up and not taken. A leave is answered :ok and both
    # shards still have the member.
    test "a leave that neither shard does: they agree, and what is read is wrong", _ctx do
      ebin =
        Upstream.group_data_mutant_ebin(
          "mutant-leave-not-done",
          "case :ets.take(table, {cluster, key, pid}) do",
          "case :ets.lookup(table, {cluster, key, pid}) do"
        )

      steps = [:quiet, {:join, "room"}, :quiet, :read, {:leave, "room"}, :quiet, :read]
      r = pair("mutant_leave_agree", ebin, steps, nil)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      member = {{[:l], nil}, {[:l], nil}}
      assert r.terminals == [{{:ok, [:ok, member, :ok, member]}, nil}]

      r = pair("mutant_leave", ebin, steps, nil, law: :join_and_leave)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupTwoProps.join_and_leave/1"
    end

    # replica.ex:6227, `select_registry_claim_winner/4`: of two claims
    # with equal times the shard of the node with the smaller name (the
    # left one) takes the smaller pid, the other shard the greater as
    # before. Each shard then has its own client as the owner.
    # (minutes of TLC)
    @tag :slow
    test "one side decides equal times the other way: found", _ctx do
      ebin =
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

      {left, right} = parted_conflict()

      r =
        pair("mutant_tie", ebin, left, right,
          times: {1, 1},
          finally: [{@props, :parted_right_wins}]
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupTwoProps.parted_right_wins/1"
    end

    # (minutes of TLC)
    @tag :slow
    test "each side prefers its own registration: found", %{ebin: _ebin} do
      ebin =
        Upstream.patched_ebin(:group, "mutant-claim-local-first", fn dir ->
          path = Path.join(dir, "lib/group/replica.ex")
          source = File.read!(path)
          from = "registry_conflict_order_key(name, key, {pid, meta, time}, resolver)"
          [_before, _after] = String.split(source, from)
          File.write!(path, String.replace(source, from, "{node(pid) == node(), #{from}}"))
        end)

      {left, right} = parted_conflict()

      r =
        pair("mutant_conflict", ebin, left, right,
          finally: [{@props, :both_read_the_same}, {@props, :one_owner}]
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupTwoProps.both_read_the_same/1"
    end
  end

  # The run of "a join while the shards find each other" on two `:peer`
  # nodes with the whole of Group, unmodified. The order of that run is
  # forced by suspending the right shard while the left Group starts and
  # the member joins (a shard that is busy for that long).
  describe "on two real nodes" do
    @interval 4_000

    setup %{ebin: ebin} do
      {pl, pr, _nr} = two_peers(ebin)
      {:ok, pl: pl, pr: pr}
    end

    defp members(peer), do: :peer.call(peer, Fix.GroupPeerRun, :members, ["room"])

    test "a join before the peer has the shard's hello arrives with anti-entropy", ctx do
      %{pl: pl, pr: pr} = ctx
      opts = [replicated_anti_entropy_interval: @interval, replicated_peer_lease_timeout: 60_000]
      :ok = :peer.call(pr, Fix.GroupPeerRun, :start, [opts])
      :ok = :peer.call(pr, Fix.GroupTwoPeer, :hold, [])
      started = System.monotonic_time(:millisecond)
      assert :peer.call(pl, Fix.GroupTwoPeer, :start_and_join, [opts, :la, "room"]) == [:ok]
      :ok = :peer.call(pr, Fix.GroupTwoPeer, :release, [])

      # the left node has its member, the right one does not, and that
      # stays so until the left shard's anti-entropy turn
      Process.sleep(div(@interval, 2))
      assert {members(pl), members(pr)} == {[:la], []}
      assert until(fn -> members(pr) == [:la] end, 200)
      assert System.monotonic_time(:millisecond) - started >= @interval - 500
    end

    # (a join after the shards know each other is there at once)
    test "a join after the shards found each other arrives at once", ctx do
      %{pl: pl, pr: pr} = ctx
      opts = [replicated_anti_entropy_interval: @interval, replicated_peer_lease_timeout: 60_000]
      :ok = :peer.call(pr, Fix.GroupPeerRun, :start, [opts])
      :ok = :peer.call(pl, Fix.GroupPeerRun, :start, [opts])
      started = System.monotonic_time(:millisecond)
      Process.sleep(300)
      assert :peer.call(pl, Fix.GroupPeerRun, :member, [:la, [{:join, "room"}]]) == [:ok]
      assert until(fn -> members(pr) == [:la] end, 20)
      assert System.monotonic_time(:millisecond) - started < @interval - 1_000
    end
  end

  # What two real nodes do with equal times. The times of two real
  # registrations are never equal (`System.system_time/0` is in
  # nanoseconds), so the nodes run a copy of Group in which that call in
  # replica.ex is the constant 1, as it is in the scenarios above; nothing
  # else is changed. The BEAM orders two pids by their numbers first,
  # whichever nodes they are of (what decides between equal numbers was
  # not looked at): the member that is started on a node that has started
  # more processes is the greater. So either node's member can be the
  # greater pid, which a model with one fixed order of the clients would
  # not show and the two orders of declaration do. The member with the
  # greater pid keeps the key on both nodes and the other, which traps
  # exits, has the signal: as in the model.
  describe "equal times on two real nodes" do
    setup do
      ebin =
        Upstream.patched_ebin(:group, "clock-is-1", fn dir ->
          path = Path.join(dir, "lib/group/replica.ex")
          source = File.read!(path)
          # the registrations' times, and the times of their projections
          8 = length(String.split(source, "System.system_time()")) - 1
          File.write!(path, String.replace(source, "System.system_time()", "1"))
        end)

      {pl, pr, nr} = two_peers(ebin)
      # the copy is what the nodes run
      for peer <- [pl, pr] do
        assert List.to_string(:peer.call(peer, :code, :which, [Group.Replica])) =~ "clock-is-1"
      end

      {:ok, pl: pl, pr: pr, nr: nr}
    end

    defp on(peer, fun, args), do: :peer.call(peer, Fix.GroupPeerRun, fun, args)

    defp member_pid(peer, tag),
      do: :peer.call(peer, :persistent_term, :get, [{Fix.GroupPeerRun, tag}])

    for {side, greater} <- [left: :la, right: :ra] do
      @tag greater: greater
      test "registered on both sides of a partition: the greater pid (the #{side} one) keeps it",
           %{pl: pl, pr: pr, nr: nr, greater: greater} do
        {greater_node, loser, loser_node} =
          if greater == :la, do: {pl, :ra, pr}, else: {pr, :la, pl}

        :ok = on(pl, :start, [])
        :ok = on(pr, :start, [])
        Process.sleep(300)
        true = :peer.call(pl, Node, :disconnect, [nr])
        assert until(fn -> :peer.call(pr, Node, :list, []) == [] end, 100)

        # (processes started and ended on one node: its next pid has a
        # greater number than the other node's)
        for _ <- 1..3000, do: :peer.call(greater_node, :erlang, :spawn, [:erlang, :self, []])

        assert on(pl, :member, [:la, [:trap_exits, {:register, "k"}]]) == [false, :ok]
        assert on(pr, :member, [:ra, [:trap_exits, {:register, "k"}]]) == [false, :ok]
        assert {on(pl, :registered, ["k"]), on(pr, :registered, ["k"])} == {:la, :ra}

        {la, ra} = {member_pid(pl, :la), member_pid(pr, :ra)}
        # the same on both nodes, and as forced
        assert :peer.call(pl, :erlang, :>, [la, ra]) == (greater == :la)
        assert :peer.call(pr, :erlang, :>, [la, ra]) == (greater == :la)

        true = :peer.call(pl, Node, :connect, [nr])

        assert until(
                 fn ->
                   {on(pl, :registered, ["k"]), on(pr, :registered, ["k"])} == {greater, greater}
                 end,
                 200
               )

        # both nodes have the one claim, with the time 1
        winner = if greater == :la, do: la, else: ra

        for peer <- [pl, pr] do
          claims = fn ->
            :peer.call(peer, Group.Replica.Data, :registry_claims, [:g, 0, nil, "k"])
          end

          assert until(fn -> length(claims.()) == 1 end, 100)

          assert [{^winner, %{tag: ^greater}, 1, _origin, _generation, _epoch, _seq}] =
                   claims.()
        end

        assert until(fn -> on(loser_node, :exit_signal, [loser]) != nil end, 100)

        assert {:group_registry_conflict, "k", %{tag: ^greater}} =
                 on(loser_node, :exit_signal, [loser])

        assert on(greater_node, :exit_signal, [greater]) == nil
        Process.sleep(300)
        assert {on(pl, :registered, ["k"]), on(pr, :registered, ["k"])} == {greater, greater}
      end
    end
  end

  # Two `:peer` nodes, connected, with the compiled Group of `ebin` and
  # the fixtures for real nodes on their code paths.
  defp two_peers(ebin) do
    dir = Path.join(System.tmp_dir!(), "gla_group_two_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    Code.put_compiler_option(:ignore_module_conflict, true)

    for file <- ["test/fixtures/group_peer_run.ex", "test/fixtures/group_two_peer.ex"],
        {mod, bin} <- Code.compile_file(file),
        do: File.write!(Path.join(dir, "#{mod}.beam"), bin)

    # (this VM has the unmodified Group on its path; `ebin` can be a copy)
    others = Enum.reject(:code.get_path(), &(to_string(&1) =~ "/upstream/group-"))
    paths = Enum.flat_map([dir, ebin | others], &[~c"-pa", to_charlist(&1)])
    id = System.unique_integer([:positive])

    nodes =
      for side <- [:left, :right] do
        {:ok, peer, node} =
          :peer.start(%{
            name: :"gla_group_two_#{side}#{id}",
            host: ~c"127.0.0.1",
            longnames: true,
            connection: :standard_io,
            # (no link but by `Node.connect/1`: parted nodes stay parted,
            # see `no_auto_connect/0` in test/step90_group_test.exs)
            args:
              paths ++
                GlaPlus.NodeRestarts.dist_args() ++
                [~c"-kernel", ~c"dist_auto_connect", ~c"never"]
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
    {pl, pr, nr}
  end

  defp until(fun, tries) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && until(fun, tries - 1)
    end
  end

  describe "parted and healed" do
    # (minutes of TLC)
    @tag :slow
    test "a join on each side while parted: both have both after the heal", %{ebin: ebin} do
      # the left member joins at 1000 and the right one at 2000; each
      # side is read while parted, at 2500 and at 2750
      left =
        [:quiet, :part, {:join, "room"}, {:sleep, 1500}, :mine] ++
          [{:sleep, 500}, :heal, :quiet, :read]

      right = [{:sleep, 2000}, {:join, "room"}, {:sleep, 750}, :mine, {:sleep, 1250}, :read]
      r = pair("parted", ebin, left, right, law: :joins_while_parted)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    # the left member joins at 1000, the nodes part at 2000, the right
    # shard is read at 3000 and the left one at 3500, the heal is at 4000
    # (minutes of TLC)
    @tag :slow
    test "a member is gone on the other side while parted, and back after the heal", %{ebin: ebin} do
      left =
        [:quiet, {:join, "room"}, :quiet, :read, :part, {:sleep, 1500}, :mine] ++
          [{:sleep, 500}, :heal, :quiet, :read]

      right = [{:sleep, 3000}, :mine, {:sleep, 2500}, :read]
      r = pair("parted_gone", ebin, left, right, law: :gone_while_parted)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    # as before, and the member is killed at 3000, while parted
    # (minutes of TLC)
    @tag :slow
    test "a member dies while parted: gone on both sides after the heal", %{ebin: ebin} do
      left =
        [:quiet, {:member, "room"}, :quiet, :read, :part, {:sleep, 1000}, :kill] ++
          [{:sleep, 500}, :mine, {:sleep, 500}, :heal, :quiet, :read]

      r =
        pair("parted_death", ebin, left, nil,
          expect_exit: [spawned1: :killed],
          law: :dies_while_parted
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  # clients :lcl (left) and :rcl (right) of Fix.GroupTwo.client/5
  #
  # `law:` a function of Fix.GroupTwoProps that says what every client
  # answered, beside the one that says the two shards agree at the end.
  # `order: :right_first` declares :rcl before :lcl: the model orders
  # pids by the order of declaration (`PidRank`), so :lcl is then the
  # greater pid.
  #
  # The two shards agree at the end: `GlaPlus.Laws.converges/3` (step
  # 107) of what each client read last of the left shard and of the
  # right one. It was `Fix.GroupTwoProps.both_read_the_same/1`, which
  # the scenarios that give their own `finally:` still use.
  defp read_the_same do
    for client <- [:lcl, :rcl] do
      GlaPlus.Laws.converges({@props, :last_read_of},
        left: {client, :left},
        right: {client, :right}
      )
    end
  end

  defp pair(name, ebin, left_steps, right_steps, opts \\ []) do
    {law, opts} = Keyword.pop(opts, :law)
    {order, opts} = Keyword.pop(opts, :order, :left_first)
    shards = [{:pid, :lshard}, {:pid, :rshard}]

    clients =
      [
        lcl:
          left_steps &&
            {Fix.GroupTwo, :client, [{:pid, :lshard}] ++ shards ++ [{:pid, :rcl}, left_steps]},
        rcl:
          right_steps &&
            {Fix.GroupTwo, :client, [{:pid, :rshard}] ++ shards ++ [{:pid, :lcl}, right_steps]}
      ]
      |> Enum.filter(&elem(&1, 1))
      |> then(&if(order == :right_first, do: Enum.reverse(&1), else: &1))

    clients =
      if length(clients) == 1 do
        Enum.map(clients, fn {name, {m, f, args}} ->
          {name, {m, f, List.replace_at(args, 3, nil)}}
        end)
      else
        clients
      end

    two(
      name,
      ebin,
      clients,
      [
        left: if(left_steps, do: [:lcl], else: []),
        right: if(right_steps, do: [:rcl], else: []),
        finally: read_the_same(),
        observe: {@props, :answers}
      ]
      |> Keyword.merge(opts)
      |> Keyword.update!(:finally, &(&1 ++ if(law, do: [{@props, law}], else: [])))
    )
  end
end
