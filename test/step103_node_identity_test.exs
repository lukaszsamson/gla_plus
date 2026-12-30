defmodule GlaPlus.Step103NodeIdentityTest do
  @moduledoc """
  `:erlang.unique_integer/0,1` counts in one VM. In the model every node
  counts on its own, 1, 2, 3, ..., and a node that starts again
  (`GlaPlus.Node`, step 99) counts from the start. Before, the model had
  one counter for all nodes of a run, which no stop of a node set back:
  an integer made later was a greater one whatever node made it.

  Model against real nodes (`GlaPlus.TwoNodes`), one outcome each:

    * two nodes: the integers of each are increasing (with `:monotonic`),
      and what the second node makes later is not greater than what the
      first made before;
    * a node that starts again: its first integer is not greater than
      the last of the node as it was; the pid and the reference of the
      new process are not those of the old one, though the node is;
    * a process that takes the hello of a server for a stale one unless
      its integer is greater than the last it was told is found: the
      law "it has the new server as its peer" fails. One that forgets
      the integer with `nodedown` passes.

  On the real nodes the integers are not 1, 2, 3 (a VM has made some when
  the test's code runs, and not the same number on each node), so the
  programs compare an integer made after forty others with one made
  first, and no numbers are in the outcomes.

  One node is as before: a counter for the run.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 900_000
  @trials 3
  @fixture "test/fixtures/node_identity.ex"
  @gone {:exit, :"$nodedown"}

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_node_identity_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp two(name, left, right, again, opts \\ []) do
    Map.merge(
      %{
        name: "node_identity_" <> name,
        files: [@fixture],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.NodeIdentity, left, [{:pid, :bob}]},
          bob: {Fix.NodeIdentity, right, [{:pid, :alice}]}
        ],
        restart:
          if(again, do: [right: [bob2: {Fix.NodeIdentity, again, [{:pid, :alice}]}]], else: []),
        keep_alive: [:alice, :bob] ++ if(again, do: [:bob2], else: []),
        # (unique integers without :positive begin above min_int and stop
        # the run where they would not be negative)
        bounds: %{max_int: 1000, min_int: -1000},
        checks: [:one_outcome]
      },
      Map.new(opts)
    )
  end

  defp outcomes(scenario) do
    r = Check.run(scenario)
    assert r.kind == :pass, Check.format(r)

    names =
      Keyword.keys(scenario.clients) ++ Keyword.keys(Keyword.get(scenario.restart, :right, []))

    for t <- r.terminals, do: TwoNodes.norm(List.to_tuple(for n <- names, do: t[n]))
  end

  @tag :full
  test "two nodes count on their own", %{dir: dir} do
    expected = {{:ok, {true, true, false, true}}, {:ok, :told}}
    assert outcomes(two("counts", :counts, :counts_later, nil)) == [expected]

    for _ <- 1..@trials do
      assert RealRuns.two(dir, Fix.NodeIdentity, :counts, :counts_later) == expected
    end
  end

  @tag :full
  test "a node that starts again counts from the start, with new pids and references",
       %{dir: dir} do
    expected =
      {{:ok, {true, false, false, true, true, true, false}}, @gone, {:ok, :made}}

    assert outcomes(two("restarts", :restarts, :makes, :makes_again)) == [expected]

    for _ <- 1..@trials do
      assert RealRuns.two(dir, Fix.NodeIdentity, :restarts, :makes,
               restart: [right: :makes_again]
             ) ==
               expected
    end
  end

  describe "a hello that is stale unless its integer is greater" do
    @law [finally: [{Fix.NodeIdentity, :has_peer}], checks: []]

    @tag :full
    test "is found with a node that starts again", %{dir: dir} do
      r = Check.run(two("tracks", :tracks, :old_server, :new_server, @law))
      text = Check.format(r)
      assert {r.kind, r.property} == {:counterexample, "Fix.NodeIdentity.has_peer/1"}, text

      lines = for l <- r.trace, do: "[#{l.proc}] #{l.text}"

      for part <- [
            "the node :right starts again",
            "sends {:hello, 20, #PID<bob>} to alice",
            "[alice] receive takes {:hello, 1, #PID<bob2>}, returns :stale"
          ] do
        assert Enum.any?(lines, &(&1 =~ part)), "no line has #{part}:\n" <> text
      end

      for _ <- 1..@trials do
        assert RealRuns.two(dir, Fix.NodeIdentity, :tracks, :old_server,
                 restart: [right: :new_server]
               ) == {{:ok, :stale}, @gone, {:ok, :said}}
      end
    end

    test "one that forgets the integer when the node goes has its peer", %{dir: dir} do
      r =
        Check.run(two("forgets", :tracks_and_forgets, :old_server, :new_server, @law))

      assert r.kind == :pass, Check.format(r)

      assert RealRuns.two(dir, Fix.NodeIdentity, :tracks_and_forgets, :old_server,
               restart: [right: :new_server]
             ) == {{:ok, :peer}, @gone, {:ok, :said}}
    end
  end

  test "the line of a stop lists the node's processes in the order of the pids" do
    r =
      Check.run(%{
        name: "node_identity_many",
        files: [@fixture],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.NodeIdentityMany, :stops, [{:pid, :bob}]},
          bob: {Fix.NodeIdentityMany, :three, [{:pid, :alice}]}
        ],
        keep_alive: [:alice, :bob],
        finally: [{Fix.NodeIdentityMany, :never}],
        checks: []
      })

    assert r.kind == :counterexample, Check.format(r)

    assert Enum.any?(
             r.trace,
             &(&1.text =~
                 "its processes end ([#PID<bob>, #PID<spawned1>, #PID<spawned2>])")
           ),
           Check.format(r)
  end

  test "one node: 1, 2, 3 in the order of the calls, whoever calls" do
    r =
      Check.run(%{
        name: "node_identity_one",
        files: [@fixture],
        clients: [alice: {Fix.NodeIdentityOne, :main, []}],
        # (unique integers without :positive begin above min_int and stop
        # the run where they would not be negative)
        bounds: %{max_int: 1000, min_int: -1000},
        checks: [:one_outcome]
      })

    assert r.kind == :pass, Check.format(r)
    # (without :positive they are negative, and count on: -7 and -5 with
    # the scenario's least integer -8; with it they are 2 and 4)
    assert [%{alice: {:ok, {[first, 2], third, 4}}}] = r.terminals
    assert first < 0 and third < 0 and third == first + 2
  end

  # The options of unique_integer/1 against the BEAM: without :positive
  # the integers are negative, and anything but :positive and :monotonic
  # is an ArgumentError.
  @tag :full
  test "the options of unique_integer/1" do
    statements = [
      ~S|:erlang.unique_integer([:monotonic]) > 0|,
      ~S|:erlang.unique_integer() > 0|,
      ~S|:erlang.unique_integer([]) > 0|,
      ~S|:erlang.unique_integer([:positive]) > 0|,
      ~S|System.unique_integer([:positive, :monotonic]) > 0|,
      ~S|a = :erlang.unique_integer([:monotonic]); a < :erlang.unique_integer([:monotonic])|,
      ~S|try do :erlang.unique_integer([:bogus]) > 0 rescue ArgumentError -> :badarg end|,
      ~S|try do :erlang.unique_integer(:positive) > 0 rescue ArgumentError -> :badarg end|,
      ~S"try do :erlang.unique_integer([:positive | :monotonic]) > 0 rescue ArgumentError -> :badarg end"
    ]

    for statement <- statements do
      assert GlaPlus.Fuzz.compare([statement]) == [:same], statement
    end
  end
end
