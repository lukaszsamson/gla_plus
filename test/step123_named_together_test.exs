defmodule GlaPlus.Step123NamedTogetherTest do
  @moduledoc """
  `node_steps: :together` with signals that are looked up when they
  arrive: a message to and a monitor of `{name, node}` (step 119) and a
  monitor of a pid of another node whose process is gone (step 120).
  From step 119 to step 122 a run with one failed `GlaNodeStepsOk` and
  was checked again with the steps apart. The argument why that is not
  needed is in `priv/tla/GlaKernel.tla` (above `GlaNodeStepsOk`); here
  each scenario is checked with the steps apart and together: the steps
  stay together, and the verdict and the ends of runs are the same.

  The scenarios of `test/fixtures/named_together.ex` have, between the
  signals, what the option makes one step of or takes first (uses of a
  public table, a persistent term, a new reference, `Process.whereis/1`,
  a sleep) on the node that sends and on the node the name is of. The
  others are step 119's and step 120's. (A Group scenario, whose shards
  send to `{shard, node}`: test/step94_group_two_shards_test.exs. The
  counts of more of them: docs/STEP41.md, step 123.)
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @named "test/fixtures/named_together.ex"
  @late "test/fixtures/late_lookup.ex"

  defp two(name, {lmod, left}, {rmod, right}, opts) do
    Map.merge(
      %{
        name: "named_together_" <> name,
        files: [@named, @late],
        nodes: [left: [:alice], right: [:bob]],
        clients: [alice: {lmod, left, [{:pid, :bob}]}, bob: {rmod, right, [{:pid, :alice}]}],
        keep_alive: [:alice, :bob],
        checks: [:one_outcome]
      },
      Map.new(opts)
    )
  end

  defp three(name, [fa, fb, fc], opts) do
    Map.merge(
      %{
        name: "named_together_" <> name,
        files: [@late],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {Fix.LateLookup, fa, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.LateLookup, fb, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.LateLookup, fc, [{:pid, :alice}, {:pid, :bob}]}
        ],
        keep_alive: [:alice, :bob, :carol],
        checks: [:one_outcome]
      },
      Map.new(opts)
    )
  end

  # the scenario with the steps apart and together: the steps stay
  # together, the same verdict and the same ends of runs
  defp both(scenario) do
    apart = Check.run(%{scenario | name: scenario.name <> "_apart"}, one_outcome_trace: false)

    together =
      Check.run(Map.put(%{scenario | name: scenario.name <> "_together"}, :node_steps, :together),
        one_outcome_trace: false
      )

    assert (apart.kind == :pass and apart.exhaustive) or
             {apart.kind, apart.property} == {:counterexample, "one_outcome"},
           Check.format(apart)

    assert together.stats[:node_steps_first] == nil, Check.format(together)
    assert Enum.any?(together.assumptions, &String.starts_with?(&1, "node_steps: :together"))
    assert {together.kind, together.property} == {apart.kind, apart.property}
    assert together.exhaustive == apart.exhaustive
    assert Enum.sort(together.terminals) == Enum.sort(apart.terminals)
    assert together.stats.distinct <= apart.stats.distinct
    {apart, together}
  end

  defp ends(r, who),
    do: r.terminals |> Enum.map(&Map.fetch!(&1, who)) |> Enum.uniq() |> Enum.sort()

  describe "the name is taken, given up and taken again between uses of a table" do
    @tag :full
    test "a message, a monitor and a message to the name: every end of the steps apart" do
      {apart, together} =
        both(
          two("juggle", {Fix.NamedTogether, :sends_watching}, {Fix.NamedTogether, :juggles}, [])
        )

      # each hello arrived while bob had the name or while he did not
      # (the first alone: he gave the name up in between); what he read
      # of the name and of his table is the same in every run
      assert ends(together, :bob) ==
               for(got <- [[], [1], [1, 2], [2]], do: {:ok, {nil, true, 2, got}})

      assert ends(together, :alice) == [{:ok, :noproc}, {:ok, :watching}]
      assert together.stats.distinct < apart.stats.distinct
    end

    @tag :full
    test "the name is of a process that sleeps beside one that uses a table" do
      {apart, together} =
        both(
          two("beside", {Fix.NamedTogether, :sends_two}, {Fix.NamedTogether, :works_beside},
            clock: :quiet,
            bounds: %{max_int: 10_000}
          )
        )

      assert ends(together, :bob) == for(got <- [[], [1, 2], [2]], do: {:ok, got})
      assert together.stats.distinct < apart.stats.distinct
    end
  end

  describe "step 119's and step 120's scenarios" do
    test "two nodes: sent and taken at any moment" do
      {_, together} =
        both(two("now", {Fix.LateLookup, :sends_now}, {Fix.LateLookup, :takes_name_now}, []))

      assert ends(together, :bob) == for(got <- [[], [1, 2], [2]], do: {:ok, got})
    end

    @tag :full
    test "two nodes: a monitor of a name nobody has, and the link goes" do
      {_, together} =
        both(two("cut", {Fix.LateLookup, :watches_nobody_cut}, {Fix.LateLookup, :boxes}, []))

      assert ends(together, :alice) ==
               for(why <- [:noconnection, :noproc], do: {:ok, {{:nobody, :right}, why}})
    end

    for {name, funs} <- [
          {"send", [:sends, :relays, :takes_name]},
          {"cast", [:casts, :relays, :serves_on_go]},
          {"monitor", [:watches, :relays, :boxes_on_go]}
        ] do
      @tag :full
      test "three nodes in a line, #{name}: the name is taken while the signal is on its way" do
        {apart, _} =
          both(three(unquote(name) <> "_line", unquote(funs), links: [{:a, :b}, {:b, :c}]))

        assert apart.kind == :counterexample
      end
    end

    @tag :full
    test "a monitor of a pid whose process is gone, and the link goes" do
      {_, together} =
        both(
          two(
            "dead",
            {Fix.NamedTogether, :watches_dead_cut},
            {Fix.NamedTogether, :sends_dead_working},
            []
          )
        )

      assert ends(together, :alice) == [{:ok, :noconnection}, {:ok, :noproc}]
    end

    @tag :full
    test "the same with a round trip behind the monitor" do
      {_, together} =
        both(
          two(
            "dead_asks",
            {Fix.LateLookup, :watches_dead_asks_cut},
            {Fix.LateLookup, :sends_dead_pongs},
            []
          )
        )

      assert ends(together, :alice) == [{:ok, :noconnection}, {:ok, :noproc}]
    end
  end
end
