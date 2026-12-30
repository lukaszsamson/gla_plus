defmodule GlaPlus.Step196OrderFixesTest do
  @moduledoc """
  The order of what a death sends (the tables for their heirs, the `DOWN`
  messages of several monitors, the tables before the name and the life of
  their owner), `nodeup` before what comes over the new connection, and
  smaller differences about nodes. Fixture `test/fixtures/order_fixes.ex`;
  docs/STEP41.md, step 196.

  Each program runs on the BEAM too (real nodes: `GlaPlus.TwoNodes`), and
  what it shows has to be among the outcomes of the model.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 600_000
  @fixture "test/fixtures/order_fixes.ex"
  @runs 100
  @async %{async_signals: true}
  @shared %{async_signals: true, shared_ets: true}

  setup_all do
    unless Code.ensure_loaded?(Fix.OrderFixes), do: Code.compile_file(@fixture)
    :ok
  end

  defp check(name, clients, opts) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "order_fixes_#{name}",
            files: [@fixture],
            clients: clients,
            keep_alive: Keyword.keys(clients),
            bounds: %{max_spawns: 2},
            observe: {GlaPlus.ModelCase, :results}
          },
          opts
        )
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)

    r
  end

  defp model(fun, opts \\ %{}) do
    r = check(fun, [client: {Fix.OrderFixes, fun, []}], opts)
    Enum.sort(Enum.uniq(for t <- r.terminals, {:ok, x} = TwoNodes.norm(t.client), do: x))
  end

  # (each run in a process of its own; the names of its tables and those of
  # the processes it started are free before the next)
  defp beam(fun) do
    Enum.uniq(for _ <- 1..@runs, do: RealRuns.alone(fn -> beam_once(fun) end))
  end

  defp beam_once(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:result, apply(Fix.OrderFixes, fun, [])}) end)

    receive do
      {:DOWN, ^ref, _, ^pid, reason} ->
        assert {:result, x} = reason
        TwoNodes.norm(x)
    after
      5_000 -> flunk("#{fun} does not end")
    end
  end

  # one outcome, the same one on both
  defp same(fun, outcome, opts \\ %{}) do
    assert beam(fun) == [outcome]
    assert model(fun, opts) == [outcome]
  end

  describe "one death sends several messages" do
    test "tables go to their heir in the order in which the owner made them" do
      same(:heirs, {:one, :two})
    end

    @tag :full
    test "... with signals on their way" do
      same(:heirs, {:one, :two}, @async)
      same(:heir_behind, {:first, {:mine, true}}, @shared)
    end

    @tag :full
    test "a table that was given to the owner has its place among its own" do
      for opts <- [%{}, @async, @shared],
          do: same(:heirs_given, {:own_1, :given, :own_2}, opts)
    end

    @tag :full
    test "an heir that ends hands them on in the order in which it got them" do
      for opts <- [%{}, @async, @shared],
          do: same(:heirs_twice, {:order_zz, :order_aa}, opts)
    end

    test "monitors with tags: in the order of the monitors" do
      same(:tags, {:zz, :aa})
    end

    @tag :full
    test "monitors with tags, with signals on their way" do
      same(:tags, {:zz, :aa}, @async)
    end

    test "async_signals: several monitors of one process, in their order" do
      same(:monitors, {1, 2, 3}, @async)
    end
  end

  describe "async_signals: the tables are gone before the owner is" do
    test "when alive? is false" do
      same(:table_after_alive, :undefined, @shared)
    end

    @tag :full
    test "when the name is free, and when a call has failed" do
      same(:table_after_whereis, :undefined, @shared)
      same(:table_after_call, :undefined, @shared)
    end

    @tag :full
    test "the name of the table can be used again, also without shared_ets" do
      same(:name_again, :order_tab, @async)
    end
  end

  test "Process.info(pid, :registered_name) is a step of its own" do
    outcomes = model(:info_then_alive)
    assert beam(:info_then_alive) -- outcomes == []

    assert outcomes ==
             Enum.sort([
               {nil, false},
               {{:registered_name, []}, false},
               {{:registered_name, []}, true},
               {{:registered_name, :order_named}, false},
               {{:registered_name, :order_named}, true}
             ])
  end

  @tag :full
  test "a name on a node that is not there, from a node without a name" do
    nowhere = :"nowhere@127.0.0.1"
    same(:call_nowhere, {:nodedown, nowhere})
    same(:send_nowhere, :hi)
    same(:cast_nowhere, :ok)
  end

  # ---- nodes

  defp two(left, right, opts \\ %{}) do
    clients = [
      alice: {Fix.OrderFixes, left, [{:pid, :bob}]},
      bob: {Fix.OrderFixes, right, [{:pid, :alice}]}
    ]

    r = check(left, clients, Map.put(opts, :nodes, left: [:alice], right: [:bob]))

    Enum.sort(
      Enum.uniq(
        for t <- r.terminals, {{:ok, a}, {:ok, _}} = TwoNodes.norm({t.alice, t.bob}), do: a
      )
    )
  end

  defp nodes(left, right, trials) do
    dir = Path.join(System.tmp_dir!(), "gla_order_fixes_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])

    try do
      for _ <- 1..trials, uniq: true do
        {{:ok, a}, {:ok, _}} = RealRuns.two(dir, Fix.OrderFixes, left, right)
        a
      end
    after
      File.rm_rf!(dir)
    end
  end

  test "nodeup comes before what the other node sends over the connection" do
    assert two(:news, :reconnects) == [{:nodedown, :nodeup, :hi}]
  end

  @tag :full
  test "... on real nodes" do
    assert nodes(:news, :reconnects, 5) == [{:nodedown, :nodeup, :hi}]
  end

  # (no order there: real nodes have shown 1, 3, 2)
  @tag :full
  test "several monitors of a process of another node: any order" do
    outcomes = two(:far_monitors, :far_watched)
    assert length(outcomes) == 6
    assert nodes(:far_monitors, :far_watched, 3) -- outcomes == []
  end

  @tag :full
  test "node_steps: the noproc of a monitor of a name can be first" do
    for steps <- [:apart, :together] do
      assert two(:nobody, :says, %{node_steps: steps, clock: :quiet}) ==
               [:m_first, :noproc_first]
    end

    assert nodes(:nobody, :says, 3) -- [:m_first, :noproc_first] == []
  end

  @tag :full
  test "a name on a node that is none of the scenario's" do
    nowhere = :"nowhere@127.0.0.1"

    for {fun, outcome} <- [
          call_nowhere: {:nodedown, nowhere},
          monitor_nowhere: {{:order_nobody, nowhere}, :noconnection},
          send_nowhere: :hi,
          cast_nowhere: :ok
        ] do
      assert two(fun, :leader) == [outcome]
      assert nodes(fun, :leader, 1) == [outcome]
    end
  end

  @tag :full
  test "the group leader a run starts with is a process of the node" do
    for {left, right, outcome} <- [
          {:leader, :leader, true},
          {:leaders, :leaders, {false, true}},
          {:leader_of_worker, :leader, true}
        ] do
      assert two(left, right) == [outcome]
      assert nodes(left, right, 1) == [outcome]
    end
  end

  # ---- what the result says it assumes

  defp says?(r, text), do: Enum.any?(r.assumptions, &(&1 =~ text))

  @tag :full
  test "three nodes and a cut: that both ends notice it at once is an assumption" do
    three = fn first ->
      check(
        "three_#{first}",
        [
          alice: {Fix.OrderFixes, first, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.OrderFixes, :rests, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.OrderFixes, :rests, [{:pid, :alice}, {:pid, :bob}]}
        ],
        %{nodes: [a: [:alice], b: [:bob], c: [:carol]]}
      )
    end

    text = "the nodes at its ends notice it at the same moment"
    assert says?(three.(:cuts), text)
    refute says?(three.(:rests), text)
  end

  @tag :full
  test "timers and signals on their way, tables and names: assumptions" do
    client = [client: {Fix.OrderFixes, :timer, []}]
    # (until step 216 a timer waited for signals on their way, and this said so)
    text = "a pending timer may fire at any moment, at most max_timer_fires times"
    assert says?(check("timer", client, @async), text)
    assert says?(check("timer", client, %{}), text)

    text = "a table is gone while its owner still has its name"
    client = [client: {Fix.OrderFixes, :heirs, []}]
    assert says?(check("heirs", client, @shared), text)
    refute says?(check("heirs", client, @async), text)
  end
end
