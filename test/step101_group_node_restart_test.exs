defmodule GlaPlus.Step101GroupNodeRestartTest do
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
  # acknowledgements; the anti-entropy timer is held).
  defp model(name, ebin, opts \\ []) do
    {law, opts} = Keyword.pop(opts, :law, name)
    {tag, opts} = Keyword.pop(opts, :tag, "")
    {counters, opts} = Keyword.pop(opts, :counters, {1, 1})
    {spawns, opts} = Keyword.pop(opts, :spawns, 0)
    {timers, opts} = Keyword.pop(opts, :timers, 8)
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
            observe: {@props, :answers},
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
  @quick [
    stops: [],
    again: [],
    registers_on_a: [],
    held: []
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
      r = model(:stops, keeps_rows(), tag: "_mutant")
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupNodeRestartProps.stops/1"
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
      r = model(:again, keeps_authority(), tag: "_mutant")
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
      r = model(:held, any_generation(), tag: "_mutant")
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupNodeRestartProps.held/1"
    end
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
    TwoNodes.run(dir, Fix.GroupNodeRestartPeer, :"#{name}_a", :"#{name}_b",
      restart: [right: :"#{name}_b2"]
    )
  end

  # three real nodes
  defp nodes3(name, dir) do
    {links, auto, _steps} = Fix.GroupNodeRestartSteps.steps(name)

    ThreeNodes.run(dir, Fix.GroupNodeRestartPeer, [:"#{name}_a", :"#{name}_b", :"#{name}_c"],
      links: links,
      auto_connect: auto,
      restart: [b: :"#{name}_b2"]
    )
  end

  describe "real nodes show the model's outcome" do
    for name <-
          [:stops, :again, :registers_again, :registers_on_a, :apart, :apart_registers] ++
            [:joins_at_once, :held, :held_registers, :parted] do
      @tag real: name
      test "#{name}", %{dir: dir} do
        assert nodes(unquote(name), dir) == @props.expected(unquote(name))
      end
    end

    for name <- [:three, :three_line] do
      @tag real: name
      test "#{name}", %{dir: dir} do
        assert nodes3(unquote(name), dir) == @props.expected(unquote(name))
      end
    end

    @tag real: :joins_before_shard
    test "joins_before_shard: one of the two", %{dir: dir} do
      assert nodes(:joins_before_shard, dir) in @props.outcomes(:joins_before_shard)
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
