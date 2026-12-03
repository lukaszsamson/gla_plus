defmodule GlaPlus.Step97GroupRestartTest do
  @moduledoc """
  wip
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
              Fix.GroupRestart,
              Fix.GroupRestartProps,
              Fix.GroupRestartSnapshot
            ]}

  @files [
    "test/fixtures/group_data.ex",
    "test/fixtures/group_run.ex",
    "test/fixtures/group_two.ex",
    "test/fixtures/group_restart.ex",
    "test/fixtures/group_restart_snapshot.ex"
  ]
  @props Fix.GroupRestartProps

  setup_all do
    ebin = Upstream.ebin(:group)
    Logger.configure(level: :none)
    Enum.each(@files, &Loader.compile_file/1)
    {:ok, ebin: ebin}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP97_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  # clients :lcl (left) and :rcl (right) of Fix.GroupRestart.client/5
  defp run(name, ebin, left_steps, right_steps, opts) do
    {stubs, opts} = Keyword.pop(opts, :stubs, %{})
    {unstub, opts} = Keyword.pop(opts, :unstub, [])
    {busy, opts} = Keyword.pop(opts, :busy, {0, 0})
    {heir, opts} = Keyword.pop(opts, :heir, false)
    {law, opts} = Keyword.pop(opts, :law)
    {finally, opts} = Keyword.pop(opts, :finally, [])
    shards = [{:pid, :lshard}, {:pid, :rshard}]

    clients =
      [
        lcl:
          left_steps &&
            {Fix.GroupRestart, :client,
             [:left] ++ shards ++ [right_steps && {:pid, :rcl}, left_steps]},
        rcl:
          right_steps &&
            {Fix.GroupRestart, :client,
             [:right] ++ shards ++ [left_steps && {:pid, :lcl}, right_steps]}
      ]
      |> Enum.filter(&elem(&1, 1))

    report(
      name,
      Check.run(
        Map.merge(
          %{
            name: "group_restart_#{name}",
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
            servers: [
              lshard:
                {Fix.GroupRestartShard,
                 if(heir, do: {1, 1, elem(busy, 0), {:pid, :lcl}}, else: {1, 1, elem(busy, 0)})},
              rshard: {Fix.GroupRestartShard, {2, 1, elem(busy, 1)}}
            ],
            clients: clients,
            nodes: [
              left: [:lshard | if(left_steps, do: [:lcl], else: [])],
              right: [:rshard | if(right_steps, do: [:rcl], else: [])]
            ],
            keep_alive: Keyword.keys(clients),
            stubs:
              Fix.GroupEts.stubs()
              |> Map.merge(Fix.GroupRestart.stubs())
              |> Map.merge(stubs)
              |> Map.drop(unstub),
            timer_budgets: %{"replica.ex:3599" => 0},
            clock: :quiet,
            observe: {@props, :answers},
            finally: finally ++ if(law, do: [{@props, law}], else: []),
            bounds: %{max_mailbox: 8, min_int: -10_000_000, max_int: 10_000_000, max_spawns: 2},
            timeout: 1300,
            workers: 4,
            translate_timeout: 400
          },
          Map.new(opts)
        )
      )
    )
  end

  @more_timers %{
    max_mailbox: 8,
    min_int: -10_000_000,
    max_int: 10_000_000,
    max_spawns: 2,
    max_timer_fires: 8
  }

  # The left shard is killed and a `Fix.GroupRestartShard` is started in
  # its place: `Group.Replica.Data.init/1` again (new tables, generation
  # 2) and `Group.Replica.init/1`. What `Group.Supervisor` does when
  # `Group.Replica.Data` ends.
  describe "a new generation" do
    # the member joins at 1000; the shard is killed at 2000 and one is
    # started at 3000; the client joins at 4000
    test "the old members are on neither side, a new join is on both", %{ebin: ebin} do
      steps =
        [:quiet, {:member, "room"}, :quiet, :read, :streams, :stop, :quiet, :theirs] ++
          [:start, :quiet, :read, {:join, "room"}, :quiet, :read, :streams]

      r = run("settled", ebin, steps, nil, expect_exit: [lshard: :killed], law: :settled)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert length(r.terminals) == 2
    end

    # At 1000 the left shard sends the right one two frames: the
    # acknowledgement of the right client's join of 975 (25 ms is the
    # shard's delay for acknowledgements) and the join of the left
    # client's member. At 1000 too the left shard is killed and one is
    # started. In some runs the right shard takes the first frame when
    # both are in its mailbox with the new shard's `peer_connect` behind
    # them: its priority turn then takes the `peer_connect`, and the new
    # shard's hello if that has come by then, before the second frame,
    # which is so a frame of the old generation taken under the new
    # one's authority. (The mutant below shows that such runs exist.)
    # In other runs the right shard acknowledges the old join to the
    # name of the left shard, which is the new shard's by then.
    # (ten minutes of TLC)
    @tag :slow
    test "frames of the old generation, taken or answered after the new hello", %{ebin: ebin} do
      {left, right} = in_flight()

      left = left ++ [:streams, {:join, "room"}, :quiet, :read, :streams]
      right = right ++ [{:sleep, 3000}, :read]

      r =
        run("in_flight", ebin, left, right,
          expect_exit: [lshard: :killed],
          bounds: @more_timers,
          law: :in_flight
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert length(r.terminals) == 1
    end

    # At 500 a member joins, the shard is killed, one is started and
    # the client joins, all at once. The new shard sends the right one
    # its head when it has the right one's hello, and its own hello
    # when it has the right one's answer to its probe, which comes
    # after: the head (or the join itself, made in between) reaches a
    # shard that still has the old generation's authority for this
    # node, and is dropped. With anti-entropy held the right shard then
    # never has the new member; the new shard's first turn (at 1500)
    # sends its head again.
    #
    # Meanwhile the right shard may have applied the old member's join
    # and acknowledges it at 525, cursor 1 of the old stream, to the
    # name of the left shard, which is the new shard's, and with the
    # token of the new shard's heads if it has taken those: the new
    # shard has its own head 1 unacknowledged then, and keeps it (it is
    # another stream), or the right shard would never be sent the join.
    # (minutes of TLC)
    @tag :slow
    test "a join at once after the restart: there after anti-entropy", %{ebin: ebin} do
      steps =
        [{:sleep, 500}, {:member, "room"}, :stop, :start, {:join, "room"}] ++
          [{:sleep, 1250}, :read, :streams]

      r =
        run("join_at_once_held", ebin, steps, nil,
          expect_exit: [lshard: :killed],
          law: :join_at_once,
          observe: nil
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupRestartProps.join_at_once/1"

      # one turn of each shard: the right one's at 1000, the new one's
      # at 1500 (then the timers are started again, and the search ends
      # where a third turn would be: not exhaustive)
      r =
        run("join_at_once", ebin, steps, nil,
          expect_exit: [lshard: :killed],
          timer_budgets: %{"replica.ex:3599" => 2},
          bounds: @more_timers,
          law: :join_at_once
        )

      assert r.kind == :pass and not r.exhaustive, Check.format(r)
    end

    # replica.ex:5408, `maybe_purge_remote_generation/4`: a changed
    # generation is treated as the same one, and nothing of the old one
    # is purged. The member of the old generation stays on the right
    # side.
    @tag :slow
    test "a mutant that purges nothing of the old generation: found", _ctx do
      ebin =
        mutant(
          "mutant-no-generation-purge",
          "defp maybe_purge_remote_generation(state, _remote_node, generation, generation), do: state",
          "defp maybe_purge_remote_generation(state, _remote_node, _old, _generation), do: state"
        )

      steps =
        [:quiet, {:member, "room"}, :quiet, :read, :streams, :stop, :quiet, :theirs] ++
          [:start, :quiet, :read, {:join, "room"}, :quiet, :read, :streams]

      r =
        run("mutant_no_purge", ebin, steps, nil,
          expect_exit: [lshard: :killed],
          law: :settled,
          observe: nil
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupRestartProps.settled/1"
    end

    # replica.ex:4129, `valid_remote_stream?/3`: a stream's generation
    # and epoch (for the default cluster the epoch is the generation)
    # are not compared with the peer's. A join of the old generation
    # that the right shard takes after the new hello is applied: the
    # member of the old generation is on the right side and not on the
    # left.
    # (minutes of TLC)
    @tag :slow
    test "a mutant that takes a stream of any generation: found", _ctx do
      ebin =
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

      {left, right} = in_flight()

      r =
        run("mutant_any_generation", ebin, left, right,
          expect_exit: [lshard: :killed],
          bounds: @more_timers,
          law: :in_flight_short,
          observe: nil
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupRestartProps.in_flight_short/1"
    end
  end

  # the right client joins at 975; the left client's member joins at
  # 1000, the left shard is killed and one is started; read at 2000
  defp in_flight do
    {[:quiet, {:member, "room"}, :stop, :start, :quiet, :read], [{:sleep, 975}, {:join, "room"}]}
  end

  # The left shard is killed and a shard is started that is given its
  # tables and does `Group.Replica.init/1` (Fix.GroupRestart's :again):
  # what `Group.Replica.Supervisor` does when a shard ends, where the
  # tables are `Group.Replica.Data`'s and go on. What a shard does when
  # it starts is the code's own here (`Fix.GroupRestart.start_up/0`).
  describe "the same generation" do
    @again [:quiet, {:member, "room"}, :quiet, :read, :stop, :again, :quiet, :read, :streams] ++
             [{:join, "room"}, :quiet, :read, :kill, :quiet, :read, :streams]

    defp again(name, ebin, opts) do
      run(
        name,
        ebin,
        @again,
        nil,
        [
          heir: true,
          unstub: Fix.GroupRestart.start_up(),
          expect_exit: [lshard: :killed, spawned1: :killed],
          # (the client has the eighteen tables' transfers in its mailbox)
          bounds: Map.put(@more_timers, :max_mailbox, 24)
        ] ++ opts
      )
    end

    # (two minutes of TLC)
    @tag :slow
    test "the members stay on both sides, and the new shard sees one end", %{ebin: ebin} do
      r = again("again", ebin, law: :again)
      # (Not exhaustive by the checker's account: tables that changed
      # hands count as shared, and their uses inside a closure are one
      # step. No other process uses them while a shard has them.)
      assert r.kind == :pass, Check.format(r)
      assert [limit] = r.limits
      assert limit =~ "shared tables"
      assert length(r.terminals) == 1
    end

    # replica.ex:413, in `init/1`: the monitors are not rebuilt. The
    # member of before the restart ends and stays on both sides.
    @tag :slow
    test "a mutant that does not monitor the members again: found", _ctx do
      ebin =
        mutant("mutant-no-monitors-rebuilt", "    state = rebuild_monitors(state)\n", "")

      r = again("mutant_no_monitors", ebin, law: :again, observe: nil)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupRestartProps.again/1"
    end
  end

  # `:erlang.send_nosuspend/3` of the left shard answers `false` once, to
  # a replica frame (Fix.GroupRestart.busy_frame/3, a budget of one).
  # `send_replica_repair_records/3` is the code's own.
  describe "one frame is not sent" do
    # at 500, before the first anti-entropy turn: registered,
    # unregistered, joined; read at 600
    @three [{:sleep, 500}, {:register, "k"}, {:unregister, "k"}, {:join, "room"}] ++
             [{:sleep, 100}, :all, :streams]

    defp busy(name, ebin, steps, opts) do
      run(
        name,
        ebin,
        steps,
        nil,
        [
          busy: {1, 0},
          stubs: %{{:erlang, :send_nosuspend, 3} => {Fix.GroupRestart, :busy_frame}},
          unstub: [{Group.Replica, :send_replica_repair_records, 3}],
          bounds: @more_timers
        ] ++ opts
      )
    end

    # (minutes of TLC)
    @tag :slow
    test "before a repair the right shard has a prefix and acknowledges no more", %{ebin: ebin} do
      r = busy("busy_before", ebin, @three, law: :before_repair)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert length(r.terminals) == 3
    end

    # read again at 1500 and at 2500: after one anti-entropy turn of
    # each shard (at 1000) and after a second (at 2000)
    # (minutes of TLC)
    @tag :slow
    test "after one anti-entropy turn both sides have all; a second changes nothing", ctx do
      steps = @three ++ [{:sleep, 900}, :all, :streams, {:sleep, 1000}, :all, :streams]

      r =
        busy("busy", ctx.ebin, steps,
          timer_budgets: %{"replica.ex:3599" => 4},
          law: :repaired
        )

      # (the timers are started a third time: not exhaustive)
      assert r.kind == :pass and not r.exhaustive, Check.format(r)
      assert length(r.terminals) == 4
    end

    # replica.ex:4714, in `apply_replica_delta_run/5`: a run that begins
    # after the cursor's next sequence is not answered with a need but
    # applied, and the cursor is put at its end. With the frame of the
    # second record (the unregistration) refused, the right shard takes
    # the third, acknowledges 3 and has "k" registered for good.
    @tag :slow
    test "a mutant that takes a record over a gap and acknowledges it: found", _ctx do
      ebin =
        mutant(
          "mutant-no-gap",
          """
                  [{first_seq, _mutations} | _] when first_seq > cursor + 1 ->
                    request_replica_need(state, source_node, stream_id, cursor + 1, advertised_head)

                  _ ->
                    {contiguous, _next_seq} = take_contiguous_replica_records(records, cursor + 1, [])
          """,
          """
                  [{first_seq, _mutations} | _] ->
                    {contiguous, _next_seq} = take_contiguous_replica_records(records, first_seq, [])
          """
        )

      r = busy("mutant_no_gap", ebin, @three, law: :before_repair, observe: nil)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupRestartProps.before_repair/1"
    end
  end

  # The left shard keeps one record of its journal
  # (`replicated_oplog_max_entries: 1`) and one of its frames is refused.
  # When the frame of the second record is the one, the third is a gap
  # for the right shard, which asks for the second; that is pruned, and
  # the left shard sends a snapshot (Fix.GroupRestartSnapshot: what is
  # the code's own for it, and that its worker is run by the shard).
  describe "one frame is not sent and the journal is pruned" do
    @tag :slow
    test "a snapshot in place of the record that is gone", %{ebin: ebin} do
      r =
        busy("snapshot", ebin, @three,
          stubs:
            Map.merge(
              %{{:erlang, :send_nosuspend, 3} => {Fix.GroupRestart, :busy_frame}},
              Fix.GroupRestartSnapshot.stubs()
            ),
          unstub:
            [{Group.Replica, :send_replica_repair_records, 3}] ++
              Fix.GroupRestartSnapshot.unstub(),
          law: :before_repair
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  # A copy of the checkout with one piece of lib/group/replica.ex
  # replaced; `from` has to occur exactly once.
  defp mutant(name, from, to) do
    Upstream.patched_ebin(:group, name, fn dir ->
      path = Path.join(dir, "lib/group/replica.ex")
      source = File.read!(path)
      [_before, _after] = String.split(source, from)
      File.write!(path, String.replace(source, from, to))
    end)
  end

  # Two `:peer` nodes with the whole of Group, unmodified, under its own
  # supervisors (Fix.GroupPeerRun.start/1): `Group.Supervisor`
  # (rest_for_one) with `Group.Replica.Data` and, after it,
  # `Group.Replica.Supervisor` (one_for_one) with the shard.
  describe "on two real nodes" do
    @interval 1_000

    setup %{ebin: ebin} do
      {pl, pr} = two_peers(ebin)
      opts = [replicated_anti_entropy_interval: @interval, replicated_peer_lease_timeout: 60_000]
      :ok = :peer.call(pr, Fix.GroupPeerRun, :start, [opts])
      :ok = :peer.call(pl, Fix.GroupPeerRun, :start, [opts])
      Process.sleep(300)
      {:ok, pl: pl, pr: pr}
    end

    defp on(peer, fun, args), do: :peer.call(peer, Fix.GroupPeerRun, fun, args)
    defp members(peer), do: on(peer, :members, ["room"])
    defp both(pl, pr), do: {members(pl), members(pr)}
    defp owners(pl, pr), do: {on(pl, :registered, ["k"]), on(pr, :registered, ["k"])}

    # what is said stays so for a while (three anti-entropy turns)
    defp stays(fun) do
      for _ <- 1..6 do
        Process.sleep(div(@interval, 2))
        assert fun.()
      end
    end

    # Data is killed: its supervisor ends the shard and starts both
    # again. The tables were Data's, so the new ones are empty, and
    # `Data.init/1` makes a new generation.
    test "Data is killed: a new generation, and the members of the old one are gone", ctx do
      %{pl: pl, pr: pr} = ctx
      assert on(pl, :member, [:la, [{:join, "room"}, {:register, "k"}]]) == [:ok, :ok]
      assert until(fn -> both(pl, pr) == {[:la], [:la]} end, 100)
      assert until(fn -> owners(pl, pr) == {:la, :la} end, 100)

      {{shard, data, old}, {shard2, data2, new}} =
        :peer.call(pl, Fix.GroupRestartPeer, :kill, [:data])

      assert shard2 != shard and data2 != data and new != old
      # (the integer of a generation: greater for the later one of a VM)
      assert elem(new, 0) > elem(old, 0)

      # the left node lists nobody at once; the right one when it has
      # the new generation's hello. The member is alive and on neither.
      assert members(pl) == []
      assert until(fn -> both(pl, pr) == {[], []} and owners(pl, pr) == {nil, nil} end, 100)
      stays(fn -> both(pl, pr) == {[], []} and owners(pl, pr) == {nil, nil} end)
      assert on(pl, :alive?, [:la])

      # a join and a registration in the new generation arrive, and stay
      assert on(pl, :member, [:lb, [{:join, "room"}, {:register, "k"}]]) == [:ok, :ok]
      assert until(fn -> both(pl, pr) == {[:lb], [:lb]} and owners(pl, pr) == {:lb, :lb} end, 100)
      stays(fn -> both(pl, pr) == {[:lb], [:lb]} and owners(pl, pr) == {:lb, :lb} end)

      # the old member can join again
      assert on(pl, :tell, [:la, {:join, "room"}]) == :ok
      assert until(fn -> both(pl, pr) == {[:la, :lb], [:la, :lb]} end, 100)
    end

    # The run of "a join at once after the restart": the right shard is
    # suspended while Data is killed on the left node and a member joins
    # (a shard that is busy for that long), so the new shard has the
    # join before it has a peer. The right node has the member after the
    # new shard's anti-entropy turn, not before.
    test "Data is killed and a member joins at once: there after anti-entropy", ctx do
      %{pl: pl, pr: pr} = ctx
      :ok = :peer.call(pr, Fix.GroupTwoPeer, :hold, [])
      started = System.monotonic_time(:millisecond)

      {{_, _, old}, {_, _, new}, [:ok]} =
        :peer.call(pl, Fix.GroupRestartPeer, :kill_and_join, [:data, :lb, "room"])

      assert new != old
      :ok = :peer.call(pr, Fix.GroupTwoPeer, :release, [])
      Process.sleep(div(@interval, 4))
      waited = System.monotonic_time(:millisecond) - started
      assert waited < @interval - 300
      assert both(pl, pr) == {[:lb], []}
      assert until(fn -> both(pl, pr) == {[:lb], [:lb]} end, 100)
      assert System.monotonic_time(:millisecond) - started >= @interval - 300
    end

    # The shard is killed: its supervisor starts it again. Data and its
    # tables go on, and so does the generation: nothing is lost, and the
    # new shard monitors the members again.
    test "the shard is killed: the same generation, and the members stay", ctx do
      %{pl: pl, pr: pr} = ctx
      assert on(pl, :member, [:la, [{:join, "room"}, {:register, "k"}]]) == [:ok, :ok]
      assert until(fn -> both(pl, pr) == {[:la], [:la]} end, 100)
      assert until(fn -> owners(pl, pr) == {:la, :la} end, 100)

      {{shard, data, old}, {shard2, data2, new}} =
        :peer.call(pl, Fix.GroupRestartPeer, :kill, [:shard])

      assert shard2 != shard and data2 == data and new == old
      assert both(pl, pr) == {[:la], [:la]}
      stays(fn -> both(pl, pr) == {[:la], [:la]} and owners(pl, pr) == {:la, :la} end)

      assert on(pl, :member, [:lb, [{:join, "room"}]]) == [:ok]
      assert until(fn -> both(pl, pr) == {[:la, :lb], [:la, :lb]} end, 100)

      # the member from before the restart ends: the new shard sees it
      on(pl, :kill, [:la])
      assert until(fn -> both(pl, pr) == {[:lb], [:lb]} and owners(pl, pr) == {nil, nil} end, 100)
      stays(fn -> both(pl, pr) == {[:lb], [:lb]} end)
    end
  end

  # Two real nodes run a copy of Group in which
  # `Group.Transport.DistErl.outgoing/5` answers `:busy` once, without
  # sending, to the next frame of the kind that is named in a persistent
  # term (as `:erlang.send_nosuspend/3` does when the buffer is busy:
  # that cannot be asked for on a real node). Nothing else is changed.
  describe "on two real nodes, one frame is not sent" do
    @interval 3_000

    setup do
      ebin =
        Upstream.patched_ebin(:group, "refuse-one-frame", fn dir ->
          path = Path.join(dir, "lib/group/transport/dist_erl.ex")
          source = File.read!(path)
          from = "    case :erlang.send_nosuspend(destination, message, [:noconnect]) do\n"

          to = """
              refused? =
                :persistent_term.get(:gla_refuse, nil) == elem(replica_message, 0) and
                  :persistent_term.erase(:gla_refuse)

              case not refused? and :erlang.send_nosuspend(destination, message, [:noconnect]) do
          """

          [_before, _after] = String.split(source, from)
          File.write!(path, String.replace(source, from, to))
        end)

      {pl, pr} = two_peers(ebin)

      for peer <- [pl, pr] do
        assert List.to_string(:peer.call(peer, :code, :which, [Group.Transport.DistErl])) =~
                 "refuse-one-frame"
      end

      opts = [replicated_anti_entropy_interval: @interval, replicated_peer_lease_timeout: 60_000]
      :ok = :peer.call(pr, Fix.GroupPeerRun, :start, [opts])
      :ok = :peer.call(pl, Fix.GroupPeerRun, :start, [opts])
      Process.sleep(300)
      {:ok, pl: pl, pr: pr}
    end

    defp refuse(peer, kind), do: :peer.call(peer, :persistent_term, :put, [:gla_refuse, kind])
    defp refused?(peer), do: :peer.call(peer, :persistent_term, :get, [:gla_refuse, nil]) == nil

    test "the last record's frame: the other node has it after the anti-entropy turn", ctx do
      %{pl: pl, pr: pr} = ctx
      assert on(pl, :member, [:la, [{:join, "room"}]]) == [:ok]
      assert until(fn -> both(pl, pr) == {[:la], [:la]} end, 100)

      :ok = refuse(pl, :delta_batch)
      started = System.monotonic_time(:millisecond)
      assert on(pl, :member, [:lb, [{:join, "room"}]]) == [:ok]
      # (the frame goes out when the sender's buffer is flushed, 5 ms later)
      assert until(fn -> refused?(pl) end, 40)

      # nothing else is written: the right node has the member when the
      # left shard's next turn has sent its head again, and not before
      Process.sleep(100)
      waited = System.monotonic_time(:millisecond) - started

      # (unless that turn was within these 100 ms)
      if both(pl, pr) == {[:la, :lb], [:la]} do
        assert until(fn -> both(pl, pr) == {[:la, :lb], [:la, :lb]} end, div(@interval, 50) + 20)
        assert System.monotonic_time(:millisecond) - started <= @interval + 1_000
      else
        assert both(pl, pr) == {[:la, :lb], [:la, :lb]}
        IO.puts("(the anti-entropy turn came within #{waited} ms of the join)")
      end

      assert on(pl, :count, ["room"]) == 2 and on(pr, :count, ["room"]) == 2
    end

    # the frame of a record that is not the last: the next record's frame
    # is a gap for the receiver, which asks for what it misses at once
    test "a frame before the last: the other node has all, whatever the turn", ctx do
      %{pl: pl, pr: pr} = ctx
      :ok = refuse(pl, :delta_batch)
      assert on(pl, :member, [:la, [{:register, "k"}]]) == [:ok]
      # (the frame goes out when the sender's buffer is flushed, 5 ms later)
      assert until(fn -> refused?(pl) end, 40)
      assert on(pl, :tell, [:la, {:unregister, "k"}]) == :ok
      assert on(pl, :tell, [:la, {:join, "room"}]) == :ok
      assert until(fn -> both(pl, pr) == {[:la], [:la]} end, div(@interval, 50) + 20)
      assert owners(pl, pr) == {nil, nil}
      Process.sleep(@interval + 500)
      assert both(pl, pr) == {[:la], [:la]} and owners(pl, pr) == {nil, nil}
      assert on(pl, :count, ["room"]) == 1 and on(pr, :count, ["room"]) == 1
    end
  end

  # Two `:peer` nodes, connected, with the compiled Group of `ebin` and
  # the fixtures for real nodes on their code paths.
  defp two_peers(ebin) do
    dir = Path.join(System.tmp_dir!(), "gla_group_restart_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    Code.put_compiler_option(:ignore_module_conflict, true)

    for file <- [
          "test/fixtures/group_peer_run.ex",
          "test/fixtures/group_two_peer.ex",
          "test/fixtures/group_restart_peer.ex"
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
          :peer.start(%{
            name: :"gla_group_restart_#{side}#{id}",
            host: ~c"127.0.0.1",
            longnames: true,
            connection: :standard_io,
            args: paths ++ [~c"-setcookie", ~c"gla_group_restart"]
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
