defmodule GlaPlus.Step98GroupThreeNodesTest do
  @moduledoc """
  WIP
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ThreeNodes, Upstream}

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
    for name <- [:found, :line_join, :line_link_goes, :line_conflict] do
      @tag scenario: name
      test "#{name}", %{ebin: ebin} do
        r = three(unquote(name), ebin)
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert r.terminals == [@props.expected(unquote(name))]
      end
    end

    # (minutes of TLC)
    for name <- [:join, :leave, :link_goes, :cut, :apart_conflict] do
      @tag :slow
      @tag scenario: name
      test "#{name}", %{ebin: ebin} do
        r = three(unquote(name), ebin)
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert r.terminals == [@props.expected(unquote(name))]
      end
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

  describe "three real nodes show the model's outcome" do
    for name <-
          [:found, :join, :leave, :link_goes, :cut, :line_join, :line_conflict] ++
            [:apart_conflict] do
      test "#{name}", %{dir: dir} do
        assert nodes(unquote(name), dir) == @props.expected(unquote(name))
      end
    end
  end
end
