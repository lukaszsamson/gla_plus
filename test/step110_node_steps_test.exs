defmodule GlaPlus.Step110NodeStepsTest do
  @moduledoc """
  `node_steps: :together`, what step 110 added (GlaKernel.tla):

    * (withdrawn: `GlaTimesOut`, a receive that does not wait (`after 0`)
      and finds nothing to take giving up before all other steps where no
      other process of its node can run. It lost an end of a run, the
      scenario "linked" below; found by a review.)
    * `GlaDozes`: a sleep begins before all other steps also beside a
      process of its node that can run (an idle server). What the step
      that ends in the sleep read is looked at again in every state
      until the clock moves (`GlaDozeOk`); where it would have come to
      something else, the check is done again with the steps apart.

  The scenarios here are controls: in each, a step taken before all
  others, if it were the wrong one, would lose an end of a run. Each is
  checked with the steps apart and together, and the two must give the
  same verdict and the same ends of runs:

    * two senders on two nodes and one mailbox, whose owner looks
      without waiting between the two;
    * a message on its way when the link goes: it arrives or is lost;
    * a message on its way when the receiver's node stops;
    * an answer that races two receives that do not wait;
    * three nodes, a tells b and c, b tells c: c sees a's two messages
      in the order they were sent and b's anywhere, three orders and
      not the other three;
    * a client whose wait for a server of its own node is ended by the
      server's end and not by its answer (a monitor and a receive, as
      Group's `local_request/3` waits; and `GenServer.call/2`);
    * a receive that does not wait, beside a process of its own node
      that links itself to it and then sends;
    * a message sent at the moment a receive's time has come;
    * a receive that does not wait, after a read of the links, where
      the process of its node that was linked has ended since and a
      process of another node sends because of that end;
    * a sleep beside an idle server that another node tells something
      at the moment the sleep ends;
    * a sleep whose step read the links of the process, beside a
      process of its node that links itself to it.

  That the conditions matter is shown outside the suite, with copies of
  the kernel that have one condition taken out (docs/STEP41.md, "Step
  110"): which copy loses an end in which of these is listed there.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag timeout: 900_000
  @fixture "test/fixtures/node_steps_110.ex"

  defp three(name, [fa, fb, fc], opts) do
    Map.merge(
      %{
        name: "node_steps_110_" <> name,
        files: [@fixture],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {Fix.NodeSteps110, fa, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.NodeSteps110, fb, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.NodeSteps110, fc, [{:pid, :alice}, {:pid, :bob}]}
        ],
        clock: :quiet,
        bounds: %{max_int: 10_000, max_mailbox: 4},
        checks: [:one_outcome],
        skip_generic: ["NoCrash"]
      },
      Map.new(opts)
    )
  end

  # the scenario with the steps apart and together: the same verdict
  # and the same ends of runs
  defp both(name, funs, opts \\ []) do
    apart = Check.run(three(name <> "_apart", funs, opts), one_outcome_trace: false)

    together =
      Check.run(three(name <> "_together", funs, [node_steps: :together] ++ opts),
        one_outcome_trace: false
      )

    assert together.kind == apart.kind, Check.format(together)
    assert together.property == apart.property
    assert Enum.sort(together.terminals) == Enum.sort(apart.terminals)
    {apart, together}
  end

  # the result says that the steps were taken together
  defp together?(r),
    do: Enum.any?(r.assumptions, &String.starts_with?(&1, "node_steps: :together"))

  defp ends(r, who),
    do: r.terminals |> Enum.map(&Map.fetch!(&1, who)) |> Enum.uniq() |> Enum.sort()

  @tag :full
  test "two senders on two nodes, one mailbox, a look without waiting in between" do
    {apart, together} = both("race", [:taker, :puts_b, :puts_c])
    assert apart.kind == :counterexample and apart.property == "one_outcome"

    assert ends(together, :alice) == [
             {:ok, {:b, :c, :c}},
             {:ok, {:b, :none, :c}},
             {:ok, {:c, :b, :b}},
             {:ok, {:c, :none, :b}}
           ]

    assert together?(together)
    refute together?(apart)
  end

  @tag :full
  test "a message on its way when the link goes: it arrives or it is lost" do
    {_apart, together} = both("cut", [:cutter, :cut_off, :idle])
    assert ends(together, :bob) == [{:ok, :lost}, {:ok, {:got, :a}}]
    assert together?(together)
  end

  @tag :full
  test "a message on its way when the receiver's node stops (checked with the steps apart)" do
    {apart, together} = both("stop", [:stopper, :passes_on, :told_or_not])
    assert ends(together, :bob) == [{:exit, :"$nodedown"}, {:ok, :passed}]
    assert ends(together, :carol) == [{:ok, :not_told}, {:ok, {:told, :a}}]
    assert length(together.terminals) == 4
    # a node that stops: the first run says so and the check is done again
    assert %{why: "GlaNodeStepsOk"} = together.stats.node_steps_first
    assert together.stats.distinct == apart.stats.distinct
    refute together?(together)
  end

  @tag :full
  test "an answer that races two receives that do not wait" do
    {_apart, together} = both("timeout", [:asker, :answerer, :idle])

    assert ends(together, :alice) == [
             {:ok, {:b, :none}},
             {:ok, {:none, :b}},
             {:ok, {:none, :none}}
           ]

    assert together?(together)
  end

  @tag :full
  test "three nodes, a tells b and c, b tells c: three orders at c, not the other three" do
    {_apart, together} = both("triangle", [:tells_both, :forwards, :takes_three])

    assert ends(together, :carol) == [
             {:ok, {:a1, :a2, :b}},
             {:ok, {:a1, :b, :a2}},
             {:ok, {:b, :a1, :a2}}
           ]

    assert together?(together)
  end

  @tag :full
  test "a wait for a server of the same node that its end ends, not its answer" do
    for {name, client} <- [{"down", :waits_for_server}, {"call_down", :calls_server}] do
      {_apart, together} = both(name, [client, :stops_server, :idle])

      assert ends(together, :alice) == [
               {:ok, :answered},
               {:ok, {:down, :noproc}},
               {:ok, {:down, :shutdown}}
             ]

      assert together?(together)
    end
  end

  @tag :full
  test "a receive that does not wait, beside a process of its node that can run" do
    {_apart, together} = both("beside", [:looks_beside, :idle, :idle])

    # no link read, and yet the message: the receive did not give up
    # before the other process had gone on
    assert ends(together, :alice) ==
             for(linked <- [false, true], got <- [:beside, :none], do: {:ok, {linked, got}})

    assert together?(together)
  end

  test "a receive whose time has come at the moment a message is sent: taken, or given up" do
    {_apart, together} = both("late", [:sends_late, :cut_off, :idle])
    assert ends(together, :bob) == [{:ok, :lost}, {:ok, {:got, :a}}]
    assert together?(together)
  end

  @tag :full
  test "a receive that does not wait, after a read that a process of its node changed since" do
    {apart, together} =
      both("linked", [:polls_linked, :links_and_ends, :relays_end],
        nodes: [a: [:alice, :bob], b: [:carol]]
      )

    assert apart.kind == :counterexample and apart.property == "one_outcome"

    # the link and the message: lost while the receive gave up first
    assert ends(together, :alice) ==
             for(linked <- [false, true], got <- [:c, :none], do: {:ok, {linked, got}})

    # Carol's monitor can find Bob gone, and such a monitor is a signal
    # to Bob's node whose noproc comes back (step 120). The steps stay
    # together (steps 120 to 122 checked this scenario apart for it).
    assert ends(apart, :alice) == ends(together, :alice)
    assert together?(together)

    # The same with the monitor made while Bob is there.
    {apart, together} =
      both("linked_watched", [:polls_linked, :links_and_ends_watched, :relays_end_watching],
        nodes: [a: [:alice, :bob], b: [:carol]]
      )

    assert apart.kind == :counterexample and apart.property == "one_outcome"

    assert ends(together, :alice) ==
             for(linked <- [false, true], got <- [:c, :none], do: {:ok, {linked, got}})

    assert ends(apart, :alice) == ends(together, :alice)
    assert together?(together)
  end

  @tag :full
  test "a sleep beside an idle server of its node begins before all others" do
    {apart, together} = both("doze_server", [:sleeps_then_asks, :tells_server_later, :idle])
    assert ends(together, :alice) == [{:ok, :started}, {:ok, :told}]
    assert together?(together)
    assert together.stats.distinct < apart.stats.distinct
  end

  @tag :full
  test "a sleep after a read of what a process of its node changes: both ends" do
    {_apart, together} = both("doze", [:sleeps_beside, :idle, :idle])
    assert ends(together, :alice) == [{:ok, false}, {:ok, true}]
    # Until step 215 the read of the links was in the step that ends in the
    # sleep: GlaDozeOk failed and the check was done apart. It is a step of
    # its own now, and the sleep's step reads nothing that others change.
    assert together?(together)
  end

  @tag :full
  test "a name clash and a sleep are separate steps even without shared_ets" do
    {_, together} = doze_name()
    assert together?(together)
  end

  @tag :full
  test "GlaDozeOk catches a name clash wrongly folded into a sleep" do
    # A refused claim leaves the heap unchanged. Treating every such use
    # as local puts the claim back in the sleep's step.
    GlaPlus.Fuzz.Race.with_kernel(
      {~S|o.h.out = <<>> /\ (GlaAlone(p) \/ Filed(p, o.h) = heap)|,
       ~S|o.h.out = <<>> /\ GlaAlone(p)|},
      fn ->
        {apart, together} = doze_name()
        assert %{distinct: n, why: "GlaDozeOk"} = together.stats.node_steps_first
        assert n < apart.stats.distinct
        refute together?(together)
      end
    )
  end

  defp doze_name do
    {apart, together} =
      both("doze_name", [:takes_beside, :gives_up, :idle],
        nodes: [a: [:alice, :bob], b: [:carol]]
      )

    assert ends(together, :alice) == [{:ok, false}, {:ok, true}]
    {apart, together}
  end
end
