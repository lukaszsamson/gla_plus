defmodule GlaPlus.Step87ObanPeerTest do
  @moduledoc """
  The leadership election of `Oban.Peers.Global` (Oban 2.22.1,
  lib/oban/peers/global.ex, unmodified) on two nodes, one peer on each.

  The peer asks for `:global.set_lock({name, node_name}, [node() | nodes()], 0)`
  at every election and keeps the answer as `leader?`. The lock, the
  branch on its result, the timer of the next election and `terminate/2`
  are the library's; telemetry, `Oban.Notifier` and the random part of
  the interval are stubs (test/fixtures/oban_peer.ex). An election is the
  message `:election`, from the peer's own timer or from a client beside
  the peer that then asks `leader?/1`.

  What is checked and found:

  1. Connected. Never two leaders at once, with the peers' own timers
     (two more elections) and with elections asked for by clients. "One
     leader at the end" does not hold: two elections at the same time can
     both be refused (each gets its own node and is refused by the other,
     and `set_lock` with no retries gives up), and then nobody leads
     until a later election. It holds when the last elections happen one
     after the other.

  2. A partition and an election on each side: both lead. This is the
     expected split brain: a lock is asked for on the nodes the peer can
     see.

  3. After the nodes reconnect nothing changes by itself: both go on
     reporting `true`. At its next election a leader asks the other node
     too, is refused there, and `:global` then removes the lock it held on
     its own node as well (global.erl, `check_replies/3`: the lock is
     deleted on every node that said `true`). So: of two elections one
     after the other, the first resigns and the second leads (the law
     "one more election on each side, then exactly one leader" holds);
     of two elections at the same time both resign and nobody leads (the
     law does not hold, the finished run has no leader). Never two
     leaders once both have had their election. Two real nodes show the
     same, see the last test.

  4. The leader is stopped (`terminate/2` deletes the lock): the other
     peer leads after its next election. The model releases the lock of
     a holder that is dead in any case, so this does not show that the
     `del_lock` of `terminate/2` is needed.

  A pass here is for these scenarios: two nodes, one election or two per
  side, a notifier that tells nobody (one test has one that delivers).

  One thing the model allows and a node probably does not: the lock
  server's release of a holder that was disconnected can come after the
  reconnection and after a new request of that holder (the trace line
  "the lock server releases a disconnected holder" after `connect`). On
  a node the `DOWN` is in the mailbox of `global_name_server` before
  anything that arrives over the new connection. The model then explores
  more runs than there are. The three ends of 3 (left leads, right
  leads, nobody) and the split brain of 2 are what two real nodes show.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Oban.Peers.Global, Fix.ObanPeerRun]}

  @client Fix.ObanClient
  @props Fix.ObanProps
  @never_two {Fix.ObanProps, :at_most_one_leader}
  @one {Fix.ObanProps, :exactly_one_leader}

  setup_all do
    {:ok, ebin: Upstream.ex_ebin(:oban, ["lib/oban/peers/global.ex"])}
  end

  # The state a peer starts with: what `start_link/1` makes of its
  # options. The configuration is a map with the two fields the peer
  # reads (in Oban a `%Oban.Config{}`).
  defp peer(node, extra \\ %{}) do
    conf = Map.merge(%{name: Oban, node: node}, extra)
    struct!(Oban.Peers.Global, conf: conf, interval: 5)
  end

  defp run(name, ebin, clients, opts) do
    {left, right} = Enum.split_with(Keyword.keys(clients), &(&1 == :lcli))

    scenario = %{
      name: "oban_peer_#{name}",
      files: ["test/fixtures/oban_peer.ex"],
      ebin: [ebin],
      modules: [Oban.Peers.Global],
      servers: [
        lpeer: {Oban.Peers.Global, peer("left")},
        rpeer: {Oban.Peers.Global, peer("right")}
      ],
      clients: clients,
      nodes: [left: [:lpeer | left], right: [:rpeer | right]],
      stubs: %{
        {:telemetry, :span, 3} => {Fix.ObanStub, :span},
        {Oban.Notifier, :listen, 2} => {Fix.ObanStub, :listen},
        {Oban.Notifier, :notify, 3} => {Fix.ObanStub, :notify},
        {Oban.Backoff, :jitter, 2} => {Fix.ObanStub, :jitter}
      },
      # the timer of the next election (schedule_election/1) is set and
      # does not fire, unless the scenario says how often
      timer_budgets: %{"global.ex:128" => 0},
      observe: {@props, :leaders}
    }

    r = Check.run(Map.merge(scenario, Map.new(opts)))

    if System.get_env("GLA_STEP87_PRINT"),
      do: IO.puts("\n== #{name}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}")

    r
  end

  defp beside(left, right) do
    [
      lcli: {@client, left, [{:pid, :lpeer}, {:pid, :rcli}]},
      rcli: {@client, right, [{:pid, :rpeer}]}
    ]
  end

  describe "connected" do
    test "the peers' own timers: never two leaders, and a run can end with none", %{ebin: ebin} do
      r =
        run("timers", ebin, [],
          timer_budgets: %{"global.ex:128" => 2},
          invariants: [@never_two]
        )

      # (a pass that is not exhaustive: the peer always sets its next
      # timer, so a run ends with the budget used up and a timer pending)
      assert r.kind == :pass, Check.format(r)
      assert Enum.sort(r.terminals) == [{false, false}, {false, true}, {true, false}]
    end

    test "one election after the other: exactly one leader at the end", %{ebin: ebin} do
      r =
        run("in_turn", ebin, beside(:elect_then_tell, :elect_when_told),
          invariants: [@never_two],
          finally: [@one]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert Enum.sort(r.terminals) == [{false, true}, {true, false}]
    end
  end

  test "a partition and an election on each side: two leaders", %{ebin: ebin} do
    r = run("partition", ebin, beside(:partition, :partitioned), invariants: [@never_two])

    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Fix.ObanProps.at_most_one_leader/1"
    assert {true, true} in r.terminals
  end

  # A random search: the name servers handle the cut at their own
  # moments, and the exhaustive check of this scenario did not end in 15
  # minutes. The run it finds is a counterexample all the same; the
  # test after this one shows it on real nodes.
  test "a cut by a third node can leave two leaders after the mesh heals", %{ebin: ebin} do
    r =
      run(
        "third_cut",
        ebin,
        [
          lcli: {@client, :start_leader, [{:pid, :lpeer}, {:pid, :rcli}]},
          rcli: {@client, :elect_on_loss, [peer("right"), {:pid, :lcli}, {:pid, :third}]},
          third: {@client, :disconnect_leader, [{:pid, :lcli}]}
        ],
        servers: [lpeer: {Oban.Peers.Global, peer("left")}],
        nodes: [left: [:lpeer, :lcli], right: [:rcli], third: [:third]],
        connect_all: true,
        search: {:random, runs: 20_000, depth: 200, seed: 7},
        bounds: %{max_spawns: 1},
        observe: {@props, :reports},
        finally: [{@props, :no_two_after_reconnect}]
      )

    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Fix.ObanProps.no_two_after_reconnect/1"
  end

  # The same on three real nodes that share their names, with the
  # unmodified peer: the second peer is elected when its node has lost
  # the leader's, and both lead when all three are connected again.
  test "real nodes: a cut by a third node leaves two leaders after the mesh heals", %{ebin: ebin} do
    true = Code.prepend_path(ebin)
    dir = Path.join(System.tmp_dir!(), "gla_oban_three_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    :ok = GlaPlus.ThreeNodes.compile(dir, ["test/fixtures/oban_peer_run.ex"])

    for _ <- 1..3 do
      assert GlaPlus.ThreeNodes.run(dir, Fix.ObanThree, [:leader, :elector, :cutter],
               connect_all: true
             ) == {{:ok, true}, {:ok, {true, true}}, {:ok, true}}
    end
  end

  describe "after the nodes reconnect" do
    # The right peer is started when the left one leads, so that the run
    # has one beginning; the clients report {partitioned, healed}.
    defp heal(name, ebin, order, opts) do
      run(
        name,
        ebin,
        [
          lcli: {@client, :lead_partition_heal, [{:pid, :lpeer}, {:pid, :rcli}, order]},
          rcli: {@client, :join_partition_heal, [peer("right")]}
        ],
        [
          servers: [lpeer: {Oban.Peers.Global, peer("left")}],
          nodes: [left: [:lpeer, :lcli], right: [:rcli]],
          keep_alive: [:lcli, :rcli],
          observe: {@props, :reports},
          bounds: %{max_spawns: 1}
        ] ++ opts
      )
    end

    defp healed(terminals) do
      for({{:ok, {ls, lh}}, {:ok, {rs, rh}}} <- terminals, do: {{ls, rs}, {lh, rh}})
      |> Enum.sort()
    end

    test "an election on each side at any time: one leader or none", %{ebin: ebin} do
      r = heal("heal", ebin, :together, finally: [{@props, :one_reported_leader}])

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.ObanProps.one_reported_leader/1"

      # {partitioned, healed}, each {left, right}. (The right side is not
      # a leader during the partition when its election comes before its
      # lock server has seen the left holder go.) Nobody leads when both
      # resign: {false, false}.
      assert healed(r.terminals) == [
               {{true, false}, {false, false}},
               {{true, false}, {false, true}},
               {{true, false}, {true, false}},
               {{true, true}, {false, false}},
               {{true, true}, {false, true}},
               {{true, true}, {true, false}}
             ]
    end

    test "an election on each side at any time: never two leaders", %{ebin: ebin} do
      r = heal("heal_never_two", ebin, :together, finally: [{@props, :no_two_reported_leaders}])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    # The left side holds its election and has its answer before the
    # right side is told to hold its own. (The right side's election of
    # the partition can still come late, after the reconnection, so this
    # covers more than "the first resigns, the second leads".)
    test "one election after the other: exactly one leader", %{ebin: ebin} do
      r = heal("heal_in_turn", ebin, :in_turn, finally: [{@props, :one_reported_leader}])

      assert r.kind == :pass and r.exhaustive, Check.format(r)

      assert r.terminals |> healed() |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Enum.sort() ==
               [{false, true}, {true, false}]
    end

    # the same with both peers there from the start, so that every
    # beginning is covered (who leads first, or nobody)
    @tag :slow
    test "from every beginning: one leader or none", %{ebin: ebin} do
      r =
        run("heal_all", ebin, beside(:partition_and_heal, :partitioned_and_healed),
          finally: [@one],
          workers: 8,
          timeout: 600
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.ObanProps.exactly_one_leader/1"
      assert Enum.sort(r.terminals) == [{false, false}, {false, true}, {true, false}]
    end
  end

  describe "the leader is stopped" do
    test "the other peer leads after its next election", %{ebin: ebin} do
      r =
        run("stop", ebin, beside(:stop_peer, :elect_when_told),
          finally: [{@props, :right_leads}],
          observe: {@props, :story}
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)

      # {the left peer led when it was stopped, the right one's answer, the end}
      assert Enum.sort(r.terminals) == [
               {{:ok, false}, {:ok, true}, {false, true}},
               {{:ok, true}, {:ok, true}, {false, true}}
             ]
    end

    # With a notifier that reaches both peers, the "down" that
    # terminate/2 sends makes the other peer hold an election by itself.
    test "with a notifier that delivers: the other peer leads without being asked", %{ebin: ebin} do
      conf = %{label: "Oban", listeners: [{:pid, :lpeer}, {:pid, :rpeer}]}

      r =
        run("stop_notified", ebin, beside(:stop_peer, :watch),
          servers: [
            lpeer: {Oban.Peers.Global, peer("left", conf)},
            rpeer: {Oban.Peers.Global, peer("right", conf)}
          ],
          stubs: %{
            {:telemetry, :span, 3} => {Fix.ObanStub, :span},
            {Oban.Notifier, :listen, 2} => {Fix.ObanStub, :listen},
            {Oban.Notifier, :notify, 3} => {Fix.ObanStub, :relay},
            {Oban.Backoff, :jitter, 2} => {Fix.ObanStub, :jitter}
          },
          finally: [{@props, :right_leads_if_left_led}],
          observe: {@props, :story}
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  describe "on two real nodes" do
    setup do
      dir = Path.join(System.tmp_dir!(), "gla_oban_peer_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      Code.put_compiler_option(:ignore_module_conflict, true)

      for {mod, bin} <- Code.compile_file("test/fixtures/oban_peer_run.ex"),
          do: File.write!(Path.join(dir, "#{mod}.beam"), bin)

      # (the two stand-ins for Oban's modules are for the peer nodes only)
      for mod <- [Oban.Notifier, Oban.Backoff], do: :code.delete(mod) && :code.purge(mod)

      on_exit(fn -> File.rm_rf!(dir) end)
      {:ok, dir: dir}
    end

    defp start_nodes(dir) do
      paths = Enum.flat_map([dir | :code.get_path()], &[~c"-pa", to_charlist(&1)])
      id = System.unique_integer([:positive])

      for side <- [:left, :right] do
        {:ok, peer, node} =
          GlaPlus.NodeRestarts.start_peer(%{
            name: :"gla_oban_#{side}#{id}",
            host: ~c"127.0.0.1",
            longnames: true,
            args: paths
          })

        {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
        {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:telemetry])
        {peer, node}
      end
    end

    defp on(peer, fun, args \\ []), do: :peer.call(peer, Fix.ObanPeerRun, fun, args)

    defp wait_until(fun, tries \\ 200) do
      cond do
        fun.() -> :ok
        tries == 0 -> flunk("the nodes did not get there")
        true -> Process.sleep(25) && wait_until(fun, tries - 1)
      end
    end

    defp connect(pl, pr, nr) do
      true = :peer.call(pl, Node, :connect, [nr])
      :ok = :peer.call(pl, :global, :sync, [])
      :ok = :peer.call(pr, :global, :sync, [])
    end

    # The left peer leads, the nodes are parted, each side has an
    # election, the nodes reconnect; `elections` then says who goes first.
    defp partition_and_heal(dir, elections) do
      [{pl, _nl}, {pr, nr}] = started = start_nodes(dir)

      try do
        connect(pl, pr, nr)
        assert on(pl, :start, ["left"]) == true
        assert on(pr, :start, ["right"]) == false
        assert {on(pl, :locks), on(pr, :locks)} == {[{Oban, "left"}], [{Oban, "left"}]}

        true = :peer.call(pl, Node, :disconnect, [nr])
        # (until the right node has seen the holder of its lock go)
        wait_until(fn -> :peer.call(pr, Node, :list, []) == [] and on(pr, :locks) == [] end)
        assert {on(pl, :elect), on(pr, :elect)} == {true, true}

        connect(pl, pr, nr)
        # reconnected and in sync: both still lead, each holds its own node
        assert {on(pl, :leader?), on(pr, :leader?)} == {true, true}
        assert {on(pl, :locks), on(pr, :locks)} == {[{Oban, "left"}], [{Oban, "right"}]}

        healed = elections.(pl, pr)
        {healed, {on(pl, :locks), on(pr, :locks)}}
      after
        for {peer, _} <- started do
          try do
            :peer.stop(peer)
          catch
            _, _ -> :ok
          end
        end
      end
    end

    test "split brain, and after the heal the first to hold an election resigns", %{dir: dir} do
      left_first = fn pl, pr ->
        left = on(pl, :elect)
        {left, on(pr, :elect)}
      end

      right_first = fn pl, pr ->
        right = on(pr, :elect)
        {on(pl, :elect), right}
      end

      together = fn pl, pr ->
        left = Task.async(fn -> on(pl, :elect) end)
        right = Task.async(fn -> on(pr, :elect) end)
        {Task.await(left), Task.await(right)}
      end

      assert partition_and_heal(dir, left_first) ==
               {{false, true}, {[{Oban, "right"}], [{Oban, "right"}]}}

      assert partition_and_heal(dir, right_first) ==
               {{true, false}, {[{Oban, "left"}], [{Oban, "left"}]}}

      # at the same time: usually both resign and no node holds a lock;
      # whatever it is, never two leaders
      {leaders, locks} = partition_and_heal(dir, together)
      assert leaders in [{false, false}, {false, true}, {true, false}]
      if leaders == {false, false}, do: assert(locks == {[], []})
    end
  end
end
