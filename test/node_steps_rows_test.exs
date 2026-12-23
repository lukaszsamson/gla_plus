defmodule GlaPlus.NodeStepsRowsTest do
  @moduledoc """
  `node_steps: :together`, rows of steps that go before all others.

  Such a row keeps every message on its way from arriving. A process that
  goes round for ever has to leave room for the others: the row ends
  after `GlaMaxTurn` counted steps, and a search that stops at a bound or
  at the time limit all the same is done again with the steps apart. So
  the crash that a message on its way leads to is found (it was not: the
  check ended inconclusive, or did not end).

  And cuts with which the steps stay together: the process that cuts is
  the only one with a message on its way. The same verdict and the same
  ends of runs as with the steps apart.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Fuzz.Race, Scenario}
  alias Fix.{NodeStepsCuts, NodeStepsRows}

  @moduletag :tlc
  @moduletag timeout: 600_000

  defp row(loop, opts \\ []) do
    args = for p <- [:alice, :bob, :carol], do: {:pid, p}

    Scenario.new(
      Map.merge(
        %{
          name: "node_steps_row_#{loop}",
          files: ["test/fixtures/node_steps_rows.ex"],
          nodes: [a: [:alice], b: [:bob], c: [:carol]],
          clients: [
            alice: {NodeStepsRows, loop, args},
            bob: {NodeStepsRows, :victim, args},
            carol: {NodeStepsRows, :done, args}
          ],
          clock: :quiet,
          # (fewer stack frames than counted steps in a row)
          bounds: %{max_int: 1_000, max_mailbox: 4, max_timer_fires: 8, max_stack: 8},
          timeout: 120,
          workers: 1
        },
        Map.new(opts)
      )
    )
  end

  for {loop, stop} <- [
        uniques: "integer bound exceeded at alice",
        refs: "stack bound exceeded at alice",
        sleeps: "stack bound exceeded at alice",
        timers: nil
      ] do
    if loop != :timers, do: @tag(:full)

    test "a process that goes round for ever does not hide a crash: #{loop}" do
      {apart, together, _} = Race.run_both(row(unquote(loop)))

      for r <- [apart, together],
          do: assert({r.kind, r.property} == {:counterexample, "NoCrash"}, Check.format(r))

      # what stopped the first search, or nothing: the row ended
      assert together.stats[:node_steps_first][:why] == unquote(stop)
    end
  end

  test "the time limit: done again with the steps apart, and the result says so" do
    # (the whole check takes about a second: without a compiler, several)
    before = System.get_env("GLA_JAVA_OPTS")
    System.put_env("GLA_JAVA_OPTS", "-Xint")

    on_exit(fn ->
      if before,
        do: System.put_env("GLA_JAVA_OPTS", before),
        else: System.delete_env("GLA_JAVA_OPTS")
    end)

    r = Check.run(row(:timers, name: "node_steps_row_time", node_steps: :together, timeout: 1))
    assert r.kind == :inconclusive, Check.format(r)
    assert r.stats.node_steps_first.why =~ "TLC did not finish within 1 s"
  end

  defp cut(name, funs, opts \\ []) do
    s =
      Scenario.new(
        Map.merge(
          %{
            name: "node_steps_cut_#{name}",
            files: ["test/fixtures/node_steps_cuts.ex"],
            nodes: [a: [:alice], b: Keyword.keys(funs) -- [:alice]],
            clients:
              for {p, f} <- funs do
                other = if p == :bob, do: :alice, else: :bob
                {p, {NodeStepsCuts, f, [{:pid, other}]}}
              end,
            checks: [:one_outcome],
            skip_generic: ["NoCrash"],
            clock: :quiet,
            bounds: %{max_int: 1_000, max_mailbox: 4, max_timer_fires: 8},
            workers: 1
          },
          Map.new(opts)
        )
      )

    {apart, together, reduced} = Race.run_both(s)
    assert reduced == :together, inspect(together.stats)
    assert together.stats.distinct < apart.stats.distinct
    assert apart.kind in [:pass, :counterexample], Check.format(apart)
    assert Race.compare(apart, together) == :same
    {together, together.terminals && Enum.sort(Enum.uniq(together.terminals))}
  end

  describe "a cut with which the steps stay together" do
    @tag :full
    test "the sender cuts behind its message" do
      {r, ends} = cut("behind", alice: :sends_cuts, bob: :takes)
      assert r.property == "one_outcome"
      assert for(e <- ends, do: e.bob) == [ok: 1, ok: :none]
    end

    @tag :full
    test "a reply in flight" do
      {r, ends} = cut("reply", alice: :asks, bob: :answers_cuts)
      assert r.kind == :pass
      assert ends == [%{alice: {:ok, :got}, bob: {:ok, :answered}}]

      {r, ends} = cut("reply_no_clock", [alice: :asks, bob: :answers_cuts], clock: false)
      assert r.property == "one_outcome"

      assert for(e <- ends, do: {elem(e.alice, 1), elem(e.bob, 1)}) ==
               [got: :answered, lost: :answered, lost: :none]
    end

    @tag :full
    test "three messages, two cuts and two links made again" do
      {r, ends} = cut("again", alice: :naps_takes, bob: :sends_cuts_sends)
      assert r.property == "one_outcome"
      assert length(ends) == 8
    end

    test "a process of the node goes round for ever beside the cut" do
      {r, _} =
        cut("loop", [alice: :crashes, bob: :sends_cuts, carol: :loops_behind],
          checks: [],
          skip_generic: []
        )

      assert r.property == "NoCrash"
    end
  end
end
