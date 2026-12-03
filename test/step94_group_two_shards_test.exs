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
  with the property that at the end both shards read the same:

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
  `replicated_anti_entropy_interval`, not before. A copy of the code in
  which a shard prefers its own node's claim is found to end with two
  owners.

  What is replaced, and what that leaves out
  (`Fix.GroupTwo.stubs/0`, `Fix.GroupStub.stubs/0`,
  `Fix.GroupPrune.stubs/0`):

    * `take_priority_control_turn/2` is written in one clause
      (`Fix.GroupTwo.priority_turn/2`): the same fifteen kinds of message
      are taken before the others, by one `receive` with a guard instead
      of fifteen clauses. With the original the generated module is
      81 MB and TLC runs out of 7 GB reading it. Step 90's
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
      of two registrations the right one is the later, always. (With
      equal times the pids would decide.) The anti-entropy timer is held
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
  one shard, named clusters, subscribers, and a registration conflict
  with equal times.

  The model: named ETS tables and persistent terms are a node's own, so
  the two shards have their thirty tables of the same names each, as on
  two nodes. Two defects of the translation were in the way and are
  mended (test/step94_translation_fixes_test.exs).

  A pass is for one scenario and its bounds. A scenario is a module of
  24 MB and 8 s of translation; TLC with four workers (distinct states,
  time, on a machine that was busy):

      the shards find each other            3 830     35 s
      the same, one message a turn          2 562     20 s   (19 MB)
      a join                                4 391     31 s
      a join and a leave                    5 222     31 s
      a member is killed                    5 624     41 s
      a join on each side                  60 496    184 s
      an early join, anti-entropy held    ~67 000    310 s   (found; two runs)
      an early join, two turns of it       75 457    194 s   (not exhaustive)
      the key on both sides, connected    128 307    372 s
      the key on both sides, parted        86 904    199 s
      the same, the mutant                 75 116    429 s   (found; two runs)
      a join on each side, parted          65 403    154 s
      a member gone while parted           38 354    108 s
      a member dies while parted           35 416     99 s

  The mailbox bound of 4 was too small (the left shard, during the
  hellos with a join). Without the one-clause priority turn: a module of
  81 MB after 23 s of translation, and TLC out of memory (a heap of
  7 GB) in the semantic processing of it after 14 minutes.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_400_000
  @compile {:no_warn_undefined,
            [Fix.GroupEts, Fix.GroupPrune, Fix.GroupStub, Fix.GroupTwo, Fix.GroupTwoProps]}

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
            servers: [lshard: {Fix.GroupShard, 1}, rshard: {Fix.GroupShard, 2}],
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
          finally: [{@props, :each_knows_the_other}]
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
          finally: [{@props, :each_knows_the_other}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "a join on the left is read on the right", %{ebin: ebin} do
      r = pair("join", ebin, [:quiet, {:join, "room"}, :quiet, :read], nil)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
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
      assert r.property == "Fix.GroupTwoProps.both_read_the_same/1"

      r =
        pair("join_early", ebin, [{:join, "room"}, {:sleep, 1500}, :read], nil,
          timer_budgets: %{"replica.ex:3599" => 2}
        )

      # (the two turns of the timer are used and it is started again: the
      # search ends where a third turn would be, so it is not exhaustive)
      assert r.kind == :pass and not r.exhaustive, Check.format(r)
      assert [{{:ok, [:ok, {same, same}]}, nil}] = r.terminals
    end

    test "a join and a leave", %{ebin: ebin} do
      steps = [:quiet, {:join, "room"}, :quiet, :read, {:leave, "room"}, :quiet, :read]
      r = pair("leave", ebin, steps, nil, [])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    # (minutes of TLC)
    @tag :slow
    test "a join on each side at once", %{ebin: ebin} do
      steps = [:quiet, {:join, "room"}, :quiet, :read]
      r = pair("join_both", ebin, steps, steps, [])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "a member is killed: gone on both sides", %{ebin: ebin} do
      steps = [:quiet, {:member, "room"}, :quiet, :read, :kill, :quiet, :read]
      r = pair("death", ebin, steps, nil, expect_exit: [spawned1: :killed])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  # the left client registers at 1000, parted; the right one at 2000;
  # the heal is at 3000, the reads are at 4000
  defp parted_conflict do
    {[:trap, :quiet, :part, {:register, "k"}, {:sleep, 2000}, :heal, :quiet, :signal, :read],
     [:trap, {:sleep, 2000}, {:register, "k"}, {:sleep, 2000}, :signal, :read]}
  end

  describe "the same key registered on both sides" do
    # (minutes of TLC)
    @tag :slow
    test "at once, connected: one owner, the other is told", %{ebin: ebin} do
      steps = [:trap, :quiet, {:register, "k"}, :quiet, :signal, :read]

      r =
        pair("conflict", ebin, steps, steps,
          finally: [{@props, :both_read_the_same}, {@props, :one_owner}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      # the first to arrive keeps the key and the other is refused; or
      # both were registered, and the later one (the right shard's clock
      # is ahead) keeps it and the left one is sent the exit signal
      assert length(r.terminals) == 3
      assert Enum.all?(r.terminals, &loser_told?/1), inspect(r.terminals)
    end

    # (minutes of TLC)
    @tag :slow
    test "while parted, then healed: one owner, the other is told", %{ebin: ebin} do
      {left, right} = parted_conflict()

      r =
        pair("conflict_parted", ebin, left, right,
          finally: [{@props, :both_read_the_same}, {@props, :one_owner}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      # one end: the right one keeps the key; the left one, which traps
      # exits, has the signal, is alive (it reads after it) and is not
      # registered on either side
      assert [{{:ok, [:ok, {:signal, {:group_registry_conflict, "k", _}}, _]}, _} = t] =
               r.terminals

      assert loser_told?(t)
    end
  end

  # That the properties can fail: a copy of the checkout in which a shard
  # prefers the claims of its own node when it selects the winner of a
  # key (replica.ex:6234).
  describe "a mutant of Group.Replica" do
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
      dir = Path.join(System.tmp_dir!(), "gla_group_two_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      Code.put_compiler_option(:ignore_module_conflict, true)

      for file <- ["test/fixtures/group_peer_run.ex", "test/fixtures/group_two_peer.ex"],
          {mod, bin} <- Code.compile_file(file),
          do: File.write!(Path.join(dir, "#{mod}.beam"), bin)

      paths = Enum.flat_map([dir, ebin | :code.get_path()], &[~c"-pa", to_charlist(&1)])
      id = System.unique_integer([:positive])

      nodes =
        for side <- [:left, :right] do
          {:ok, peer, node} =
            :peer.start(%{
              name: :"gla_group_two_#{side}#{id}",
              host: ~c"127.0.0.1",
              longnames: true,
              connection: :standard_io,
              args: paths ++ [~c"-setcookie", ~c"gla_group_two"]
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
      {:ok, pl: pl, pr: pr}
    end

    defp members(peer), do: :peer.call(peer, Fix.GroupPeerRun, :members, ["room"])

    defp until(fun, tries) do
      cond do
        fun.() -> true
        tries == 0 -> false
        true -> Process.sleep(50) && until(fun, tries - 1)
      end
    end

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

  # {what :lcl answered, what :rcl answered}, each
  # [register, signal, {{_, owner on the left}, {_, owner on the right}}]:
  # the client that is not the owner was refused or was sent the signal
  defp loser_told?({{:ok, [lreg, lsig, {{_, owner}, {_, owner}}]}, {:ok, [rreg, rsig, _]}}) do
    {reg, sig} = if owner == {:pid, "lcl"}, do: {rreg, rsig}, else: {lreg, lsig}

    owner in [{:pid, "lcl"}, {:pid, "rcl"}] and
      (reg == {:error, :taken} or match?({:signal, {:group_registry_conflict, "k", _}}, sig))
  end

  defp loser_told?(_), do: false

  describe "parted and healed" do
    # (minutes of TLC)
    @tag :slow
    test "a join on each side while parted: both have both after the heal", %{ebin: ebin} do
      left = [:quiet, :part, {:join, "room"}, {:sleep, 2000}, :heal, :quiet, :read]
      right = [{:sleep, 2000}, {:join, "room"}, {:sleep, 2000}, :read]
      r = pair("parted", ebin, left, right)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    # the left member joins at 1000, the nodes part at 2000, the right
    # shard is read at 3000 and the left one at 3500, the heal is at 4000
    # (minutes of TLC)
    @tag :slow
    test "a member is gone on the other side while parted, and back after the heal", %{ebin: ebin} do
      left =
        [:quiet, {:join, "room"}, :quiet, :part, {:sleep, 1500}, :mine] ++
          [{:sleep, 500}, :heal, :quiet, :read]

      right = [{:sleep, 3000}, :mine, {:sleep, 2500}, :read]
      r = pair("parted_gone", ebin, left, right)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      me = [{:pid, "lcl"}]

      assert r.terminals == [
               {{:ok, [:ok, {me, nil}, {{me, nil}, {me, nil}}]},
                {:ok, [{[], nil}, {{me, nil}, {me, nil}}]}}
             ]
    end

    # as before, and the member is killed at 3000, while parted
    test "a member dies while parted: gone on both sides after the heal", %{ebin: ebin} do
      left =
        [:quiet, {:member, "room"}, :quiet, :part, {:sleep, 1000}, :kill] ++
          [{:sleep, 1000}, :heal, :quiet, :read]

      r =
        pair("parted_death", ebin, left, nil, expect_exit: [spawned1: :killed])

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [{{:ok, [:ok, {{[], nil}, {[], nil}}]}, nil}] = r.terminals
    end
  end

  # clients :lcl (left) and :rcl (right) of Fix.GroupTwo.client/5
  defp pair(name, ebin, left_steps, right_steps, opts \\ []) do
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
        finally: [{@props, :both_read_the_same}],
        observe: {@props, :answers}
      ] ++ opts
    )
  end
end
