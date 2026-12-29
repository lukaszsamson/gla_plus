defmodule GlaPlus.Step165HistoryTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias GlaPlus.Laws.Distributed
  alias Fix.History165, as: H
  @history {__MODULE__, :history}
  def history(list), do: list
  def accepted(_), do: [1, 2]
  def dropped(_), do: [2]

  test "demand is per tag and a prefix cannot borrow future credits" do
    refute Distributed.demand_respected([{:ask, :a, 2}, {:events, :b, [1]}], @history)

    refute Distributed.demand_respected(
             [{:ask, :a, 1}, {:events, :a, [1, 2]}, {:ask, :a, 1}],
             @history
           )

    refute Distributed.no_events_after_cancel(
             [{:cancel, :a}, {:ask, :a, 1}, {:events, :a, [1]}],
             @history
           )

    assert Distributed.no_events_after_cancel([{:cancel, :a}, {:events, :b, [1]}], @history)
  end

  test "a drop cannot conceal a duplicate or an unexpected delivery" do
    for delivered <- [[], [2], [1, 1], [3]] do
      refute Distributed.delivery_accounted_for(
               delivered,
               {__MODULE__, :accepted},
               @history,
               {__MODULE__, :dropped}
             )
    end
  end

  test "writes and dependencies belong to one client" do
    write = {:write, :alice, :k, 3}
    assert Distributed.read_your_writes([write, {:read, :bob, :k, 1}], @history)

    refute Distributed.read_your_writes(
             [write, {:write, :alice, :k, 2}, {:read, :alice, :k, 2}],
             @history
           )

    refute Distributed.causal_delivery([{:alice, :a, []}, {:bob, :b, [:a]}], @history)
  end

  test "a late or missing recovery fails even if another outage recovered" do
    assert Distributed.eventually_recovered([:down, :down, :up], @history, 2)
    refute Distributed.eventually_recovered([:down, :down, :up], @history, 1)
    refute Distributed.eventually_recovered([:down, :up, :down], @history, 2)
    assert_raise ArgumentError, fn -> Laws.eventually_recovered(@history, 0) end
  end

  @tag :tlc
  @tag timeout: 180_000
  test "a feed serving a published batch and six ways it can go wrong" do
    cases = [
      ok: nil,
      extra: "demand_respected/2",
      late: "no_events_after_cancel/2",
      stale: "read_your_writes/2",
      lost: "delivery_accounted_for/4",
      offline: "eventually_recovered/3",
      reversed: "causal_delivery/2"
    ]

    scenarios =
      for {mode, _} <- cases do
        %{
          name: "history165_#{mode}",
          files: ["test/fixtures/history165.ex"],
          nodes: [left: [:alice], right: [:bob]],
          clients: [alice: {H, :client, [{:pid, :bob}]}, bob: {H, :serve, [mode]}],
          finally: [
            Laws.no_events_after_cancel({H, :stream}),
            Laws.demand_respected({H, :stream}),
            Laws.delivery_accounted_for({H, :accepted}, {H, :delivered}, {H, :dropped}),
            Laws.read_your_writes({H, :reads}),
            Laws.causal_delivery({H, :deliveries}),
            Laws.eventually_recovered({H, :probes}, 1)
          ]
        }
      end

    results = Check.run_many(scenarios)
    assert length(results) == length(cases)

    for {{_, failure}, r} <- Enum.zip(cases, results) do
      if failure do
        assert r.kind == :counterexample and
                 r.property == "GlaPlus.Laws.Distributed." <> failure,
               Check.format(r)
      else
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end
    end
  end
end
