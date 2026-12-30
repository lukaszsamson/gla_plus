defmodule GlaPlus.Step99NodeRestartTest do
  @moduledoc """
  A node that stops and starts again under its name, in the model and on
  real nodes (`GlaPlus.TwoNodes`, `GlaPlus.ThreeNodes`: `:peer` nodes
  that are stopped with `:peer.stop/1` and started again with the same
  name). A process of another node asks for it with
  `GlaPlus.Node.stop/1` and `start/1`; `restart:` lists what the node
  has when it starts again.

  What the nodes show has to be one of the model's outcomes, and where
  the model has one outcome it is the one written here:

    * a monitor, a monitor of a name, a link and a node monitor over a
      node that stops: `:noconnection` and `nodedown`; and while it is
      down: a message is lost, a monitor and a link end with
      `:noconnection`, `Node.connect/1` is false;
    * `monitor_nodes`: the stop is news, the start is none; the first
      message makes the link, and both sides are told `nodeup`;
    * a server under a name: `{name, node}` is the new process once it
      has the name, a message sent before that is lost; the pid of the
      old one is another pid, a message to it goes nowhere and a
      monitor of it says `:noproc`;
    * `:pg`: the members of the node go with it, the new node's scope
      has who joins it;
    * three nodes: a client whose request the stop takes asks again and
      is answered by the new server; every node is told of the stop and
      has its link to the new node when it makes it; a node that was
      apart from the one that stopped is told nothing, connects and
      reaches the new server;
    * a node stopped at any moment of a request: answered or
      `:noconnection`, and the nodes show one of those;
    * a client that keeps the pid it was given first is found: nobody
      answers at that pid after the node has started again.

  Every check is exhaustive within its bounds.

  A process that stops its own node, a node that is no node of the
  scenario, more starts than `restart:` has entries, `:global` with a
  node that stops, and `lifecycle` stop the check.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, ThreeNodes, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @fixture "test/fixtures/node_restart.ex"

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_node_restart_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])
    :ok = ThreeNodes.compile(dir, [])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp two(name, left, right, again, opts \\ []) do
    Map.merge(
      %{
        name: "node_restart_" <> name,
        files: [@fixture],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.NodeRestart, left, [{:pid, :bob}]},
          bob: {Fix.NodeRestart, right, [{:pid, :alice}]}
        ],
        restart:
          if(again, do: [right: [bob2: {Fix.NodeRestart, again, [{:pid, :alice}]}]], else: []),
        keep_alive: [:alice, :bob] ++ if(again, do: [:bob2], else: []),
        checks: [:one_outcome]
      },
      Map.new(opts)
    )
  end

  defp three(name, [fa, fb, fc], again, opts \\ []) do
    Map.merge(
      %{
        name: "node_restart3_" <> name,
        files: [@fixture],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {Fix.NodeRestart3, fa, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.NodeRestart3, fb, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.NodeRestart3, fc, [{:pid, :alice}, {:pid, :bob}]}
        ],
        restart:
          if(again,
            do: [b: [bob2: {Fix.NodeRestart3, again, [{:pid, :alice}, {:pid, :carol}]}]],
            else: []
          ),
        keep_alive: [:alice, :bob, :carol] ++ if(again, do: [:bob2], else: []),
        checks: [:one_outcome]
      },
      Map.new(opts)
    )
  end

  # what every process ended with, in the order of the harness: the
  # first processes, then the one of the node that started again
  defp outcomes(scenario) do
    r = Check.run(scenario)

    assert r.kind == :pass or {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    names =
      Keyword.keys(scenario.clients) ++
        Keyword.keys(Keyword.get(scenario.restart, :right, [])) ++
        Keyword.keys(Keyword.get(scenario.restart, :b, []))

    for t <- r.terminals, do: TwoNodes.norm(List.to_tuple(for n <- names, do: t[n]))
  end

  defp restart(_side, nil), do: []
  defp restart(side, again), do: [restart: [{side, again}]]

  @gone {:exit, :"$nodedown"}

  describe "two nodes: one outcome in the model, and two nodes show it" do
    for {name, left, right, again, expected} <- [
          {"watch", :watch, :named, nil,
           {{:ok,
             {:noconnection, :noconnection, :noconnection, :nodedown, :noconnection,
              :noconnection, :nodedown, false, []}}, @gone}},
          {"news", :news, :idle, :greets,
           {{:ok, {:right, [], :right, :nothing, [:right]}}, @gone, {:ok, {[], :left, [:left]}}}},
          {"server", :asks_twice, :serves, :serves_later,
           {{:ok, {true, false, true, true, :noproc, :nothing}}, @gone, {:ok, :served}}},
          {"pg", :pg_watch, :pg_member, :pg_member_again,
           {{:ok, {:back, false}}, @gone, {:ok, true}}}
        ] do
      if name not in ["watch"], do: @tag(:full)

      test name, %{dir: dir} do
        expected = unquote(Macro.escape(expected))
        again = unquote(again)

        assert outcomes(two(unquote(name), unquote(left), unquote(right), again)) == [expected]

        seen =
          for _ <- 1..@trials do
            RealRuns.two(
              dir,
              Fix.NodeRestart,
              unquote(left),
              unquote(right),
              restart(:right, again)
            )
          end

        assert Enum.uniq(seen) == [expected]
      end
    end
  end

  describe "three nodes: one outcome in the model, and three nodes show it" do
    for {name, funs, again, expected} <- [
          {"retries", [:retries, :slow_server, :operator], :server_again,
           {{:ok, {:noconnection, :answered, false}}, @gone, {:ok, :ok}, {:ok, :served}}},
          {"told", [:told_a, :told_b, :told_c], :told_b_again,
           {{:ok, {:b, [:c], :b, [:b, :c]}}, @gone, {:ok, {:b, [:a]}}, {:ok, :started}}},
          {"apart", [:apart_a, :apart_b, :apart_c], :apart_b_again,
           {{:ok, {:b, :noconnection, :nothing, :b, false, [:b, :c]}}, @gone,
            {:ok, {:b, :b, [:a, :b]}}, {:ok, [:a, :c]}}}
        ] do
      @tag :full
      test name, %{dir: dir} do
        expected = unquote(Macro.escape(expected))
        again = unquote(again)

        assert outcomes(three(unquote(name), unquote(funs), again)) == [expected]

        seen =
          for _ <- 1..@trials do
            RealRuns.three(dir, Fix.NodeRestart3, unquote(funs), restart(:b, again))
          end

        assert Enum.uniq(seen) == [expected]
      end
    end
  end

  @tag :full
  test "a node stopped at any moment of a request: answered or noconnection", %{dir: dir} do
    funs = [:asks_when_told, :serves_once, :stops_any_time]
    outcomes = outcomes(three("any_moment", funs, nil))

    assert Enum.sort(Enum.uniq(for {alice, _bob, carol} <- outcomes, do: {alice, carol})) ==
             [{{:ok, :answered}, {:ok, :ok}}, {{:ok, :noconnection}, {:ok, :ok}}]

    for _ <- 1..@trials do
      assert RealRuns.three(dir, Fix.NodeRestart3, funs) in outcomes
    end
  end

  describe "a client that keeps the pid of a server whose node starts again" do
    @law [
      bounds: %{max_int: 3000},
      clock: :quiet,
      finally: [{Fix.NodeRestart, :answered}],
      checks: []
    ]

    test "is found, and the run reads as what happened", %{dir: dir} do
      r = Check.run(two("keeps_pid", :keeps_pid, :serves, :serves_again, @law))
      text = Check.format(r)
      assert {r.kind, r.property} == {:counterexample, "Fix.NodeRestart.answered/1"}, text

      lines = for l <- r.trace, do: "[#{l.proc}] #{l.text}"

      for part <- [
            "[alice] has asked for it: the node :right stops; its processes end ([#PID<bob>]); its links, names and tables are gone",
            "[alice] GlaPlus.Node.stop(:right) returns",
            "[alice] has asked for it: the node :right starts again, with [#PID<bob2>]; it has no link yet",
            "[bob2] register(:srv, #PID<bob2>)",
            "sends {:ping, #PID<alice>} to bob",
            "[alice] returns :no_answer"
          ] do
        assert Enum.any?(lines, &(&1 =~ part)), "no line has #{part}:\n" <> text
      end

      assert RealRuns.two(dir, Fix.NodeRestart, :keeps_pid, :serves,
               restart: [right: :serves_again]
             ) ==
               {{:ok, :no_answer}, @gone, {:ok, :nobody_asked}}
    end

    @tag :full
    test "one that asks at the name is answered", %{dir: dir} do
      r = Check.run(two("keeps_name", :keeps_name, :serves, :serves_again, @law))
      assert r.kind == :pass, Check.format(r)

      assert RealRuns.two(dir, Fix.NodeRestart, :keeps_name, :serves,
               restart: [right: :serves_again]
             ) ==
               {{:ok, :answered}, @gone, {:ok, :served}}
    end
  end

  @tag :full
  test "what a node had is gone when it starts again, twice", %{dir: dir} do
    expected =
      {{:ok, {{:undefined, :none, nil, nil, nil}, {:undefined, :none, nil, nil, nil}, false}},
       @gone, @gone, {:ok, :ended}}

    scenario =
      two("twice", :cycles, :keeps, nil,
        restart: [
          right: [bob2: {Fix.NodeRestart, :fresh_then_waits, [{:pid, :alice}]}],
          right: [bob3: {Fix.NodeRestart, :fresh_then_ends, [{:pid, :alice}]}]
        ],
        keep_alive: [:alice, :bob, :bob2, :bob3],
        bounds: %{max_spawns: 6}
      )

    r = Check.run(scenario)
    assert r.kind == :pass, Check.format(r)

    assert for(t <- r.terminals, do: {t.alice, t.bob, t.bob2, t.bob3}) == [expected]

    assert RealRuns.two(dir, Fix.NodeRestart, :cycles, :keeps,
             restart: [right: :fresh_then_waits, right: :fresh_then_ends]
           ) == expected
  end

  test "a node that is not started again: its restart process is never there" do
    r = Check.run(two("never_again", :watch, :named, :greets))
    assert r.kind == :pass, Check.format(r)
    assert [%{bob: @gone, bob2: {:exit, :"$unborn"}}] = r.terminals
  end

  describe "what is not modelled stops the check" do
    for {name, left, again, opts, text} <- [
          {"own_node", :stops_itself, nil, [], "its own node"},
          {"no_node", :stops_nobody, nil, [], "one of the nodes"},
          {"twice", :starts_twice, :done, [], "more often than restart:"},
          {"no_entry", :news, nil, [], "more often than restart:"},
          {"global_names", :stops_with_global, nil, [], "while :global has names or locks"},
          {"global_after", :global_after, nil, [], ":global after a node has stopped"},
          {"lifecycle", :stops, nil, [lifecycle: true], "with lifecycle"}
        ] do
      if name not in ["global_after"], do: @tag(:full)

      test name do
        r =
          Check.run(
            two("odd_" <> unquote(name), unquote(left), :done, unquote(again), unquote(opts))
          )

        assert r.kind == :unsupported and r.reason =~ unquote(text), Check.format(r)
      end
    end

    test "restart: for a node that is none, with no process, or a pid nobody can have" do
      base = two("bad", :watch, :named, nil)
      proc = {Fix.NodeRestart, :done, [1]}

      for bad <- [
            [c: [bob2: proc]],
            [right: []],
            [right: [bob2: {Fix.NodeRestart, :done}]],
            [right: [bob2: {Fix.NodeRestart, :done, [{:pid, :bob2}]}]]
          ] do
        assert_raise ArgumentError, fn -> Check.run(%{base | restart: bad}) end
      end

      assert_raise ArgumentError, ~r/not known before it starts/, fn ->
        Check.run(%{
          base
          | restart: [right: [bob2: proc]],
            clients: [
              alice: {Fix.NodeRestart, :watch, [{:pid, :bob2}]},
              bob: {Fix.NodeRestart, :named, [{:pid, :alice}]}
            ]
        })
      end

      assert_raise ArgumentError, fn ->
        Check.run(%{name: "bad", files: [@fixture], clients: [], restart: [right: [bob2: proc]]})
      end
    end
  end
end
