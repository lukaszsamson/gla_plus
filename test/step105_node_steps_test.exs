defmodule GlaPlus.Step105NodeStepsTest do
  @moduledoc """
  `node_steps: :together`: what a process does between two uses of a
  table of its node is one step where no other process of the node can
  run before it has gone on, and a step that only the process itself or
  its node can tell (a new reference, a persistent term, the return of a
  callback with `:noreply`, ...) is taken before all others.

  Every scenario is checked with the steps apart (the default) and
  together; the two must find the same ends of runs and the same
  verdict:

    * three nodes that use tables of their own and pass a token: far
      fewer states, one outcome;
    * the order in which two messages from two nodes are taken decides
      what a table says: both orders are found;
    * a reader that a message from another node wakes between two writes
      of a process of its own node: the four things it can read are all
      found, and the law "the rows are equal" fails in both;
    * the same with a reader that sleeps instead: it cannot run before
      the writer has gone on, and the rows are equal;
    * a writer that is linked to a process of another node, which ends
      it between two writes: the check stops at the link, says so, and
      runs again with the steps apart;
    * the scenario does not qualify (a law of every state, one node, a
      clock that moves on its own): the steps stay apart and the result
      does not say otherwise.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Scenario}

  @moduletag :tlc
  @moduletag timeout: 900_000
  @fixture "test/fixtures/node_steps.ex"

  defp three(name, [fa, fb, fc], opts) do
    Map.merge(
      %{
        name: "node_steps_" <> name,
        files: [@fixture],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {Fix.NodeSteps, fa, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.NodeSteps, fb, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.NodeSteps, fc, [{:pid, :alice}, {:pid, :bob}]}
        ],
        shared_ets: true,
        clock: :quiet,
        bounds: %{max_int: 1000, max_mailbox: 4},
        checks: [:one_outcome]
      },
      Map.new(opts)
    )
  end

  # the scenario with the steps apart and together
  defp both(name, funs, opts) do
    apart = Check.run(three(name <> "_apart", funs, opts), one_outcome_trace: false)

    together =
      Check.run(three(name <> "_together", funs, [node_steps: :together] ++ opts),
        one_outcome_trace: false
      )

    {apart, together}
  end

  # the result says that the steps were taken together
  defp together?(r),
    do: Enum.any?(r.assumptions, &String.starts_with?(&1, "node_steps: :together"))

  defp alice(r), do: r.terminals |> Enum.map(& &1.alice) |> Enum.sort()

  defp same(apart, together) do
    assert together.kind == apart.kind, Check.format(together)
    assert together.property == apart.property
    assert Enum.sort(together.terminals) == Enum.sort(apart.terminals)
  end

  test "tables of three nodes: one outcome, a fraction of the states" do
    {apart, together} = both("ring", [:ring_a, :ring_b, :ring_c], [])
    assert apart.kind == :pass, Check.format(apart)
    same(apart, together)
    assert alice(together) == [{:ok, {3, 6}}]
    assert together.stats.distinct * 4 < apart.stats.distinct
    assert together?(together)
    refute together?(apart)
  end

  @tag :full
  test "the order of two deliveries: both are found" do
    {apart, together} = both("order", [:keeper, :puts_b, :puts_c], [])
    assert apart.kind == :counterexample and apart.property == "one_outcome"
    same(apart, together)

    assert alice(together) == [
             {:ok, {:b, :c, [last: :c], [count: 2]}},
             {:ok, {:c, :b, [last: :b], [count: 2]}}
           ]

    assert together.stats.distinct * 4 < apart.stats.distinct
  end

  @tag :full
  test "a reader woken from another node between two writes: all it can read is found" do
    {apart, together} = both("reader", [:writer, :relay, :idle], [])
    same(apart, together)
    assert alice(together) == for(x <- [0, 1], y <- [0, 1], do: {:ok, {x, y}})
  end

  test "... and the law that the rows are equal fails with the steps together" do
    law = [checks: [], finally: [{Fix.NodeSteps, :rows_equal}]]
    {apart, together} = both("reader_law", [:writer, :relay, :idle], law)
    assert apart.kind == :counterexample, Check.format(apart)
    assert together.kind == :counterexample, Check.format(together)
    assert together.property == apart.property
    assert together?(together)
  end

  @tag :full
  test "a reader that sleeps cannot run before the writer has gone on" do
    {apart, together} = both("sleeper", [:writer_sleeper, :relay, :idle], [])
    assert apart.kind == :pass, Check.format(apart)
    same(apart, together)
    assert alice(together) == [{:ok, {1, 1}}]
    assert together.stats.distinct < apart.stats.distinct
  end

  @tag :full
  test "a link to another node: the check runs again with the steps apart" do
    opts = [expect_exit: [bob: :boom], allow_crash: true]
    {apart, together} = both("ended", [:holder, :ender, :idle], opts)
    same(apart, together)
    assert alice(together) == [{:ok, {0, 0}}, {:ok, {1, 0}}, {:ok, {1, 1}}]
    # the first run stopped where the link was made
    assert %{distinct: n} = together.stats.node_steps_first
    assert n < apart.stats.distinct
    assert together.stats.distinct == apart.stats.distinct
    refute together?(together)
  end

  describe "a scenario that does not qualify keeps the steps apart" do
    defp qualifies?(opts) do
      three("q", [:ring_a, :ring_b, :ring_c], [node_steps: :together] ++ opts)
      |> Scenario.new()
      |> Scenario.node_steps?()
    end

    test "what is read from the end of a run qualifies; what looks at every state does not" do
      assert qualifies?([])
      assert qualifies?(finally: [{Fix.NodeSteps, :rows_equal}])
      refute qualifies?(invariants: [{Fix.NodeSteps, :rows_equal}])
      refute qualifies?(clock: true)
      refute qualifies?(async_signals: true)
      refute qualifies?(lifecycle: true)
      refute qualifies?(node_steps: :apart)
    end

    test "one node: nothing is taken together" do
      scenario = %{
        name: "node_steps_one_node",
        files: [@fixture],
        clients: [alice: {Fix.NodeSteps, :idle, [1, 2]}],
        node_steps: :together,
        checks: [:one_outcome]
      }

      refute scenario |> Scenario.new() |> Scenario.node_steps?()
      r = Check.run(scenario)
      assert r.kind == :pass, Check.format(r)
      refute together?(r)
    end

    test "a value that is no choice is refused" do
      assert_raise ArgumentError, fn ->
        Scenario.new(three("bad", [:ring_a, :ring_b, :ring_c], node_steps: true))
      end
    end
  end

  # A server of b tells alice (on a) that it is armed, and returns with
  # another state; alice, told, stops b. What the server is left with
  # is the state of its last return: :before if the stop came first.
  # A return with :noreply is a step taken before all others, and with
  # it the stop could not come first: the steps are left apart where a
  # node stops (GlaNodeStepsOk), and both ends are found.
  @tag :full
  test "a node that stops: checked with the steps apart, both ends found" do
    run = fn name, opts ->
      Check.run(
        Map.merge(
          %{
            name: "node_steps_halt_" <> name,
            files: ["test/fixtures/node_steps_halt.ex"],
            servers: [srv: {Fix.NodeStepsHalt, []}],
            clients: [alice: {Fix.NodeStepsHalt, :client, [{:pid, :srv}]}],
            nodes: [a: [:alice], b: [:srv]],
            clock: :quiet,
            observe: {Fix.NodeStepsHalt, :seen},
            checks: [:one_outcome]
          },
          Map.new(opts)
        )
      )
    end

    apart = run.("apart", [])
    together = run.("together", node_steps: :together)
    assert apart.kind == :counterexample, Check.format(apart)
    assert Enum.sort(apart.terminals) == [:after, :before]
    same(apart, together)
    refute together?(together)
    assert together.stats.node_steps_first
  end
end
