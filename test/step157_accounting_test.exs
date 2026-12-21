defmodule GlaPlus.Step157AccountingTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias GlaPlus.Laws.Distributed
  alias Fix.Accounting

  def ids(view), do: view.ids
  def answers(view), do: view.answers

  test "a duplicate or an unexpected id cannot account for another request" do
    for answers <- [[a: {:ok, 1}, a: {:error, :busy}], [a: {:ok, 1}, c: {:ok, 2}], [a: :ok]] do
      refute Distributed.requests_accounted_for(
               %{ids: [:a, :b], answers: answers},
               {__MODULE__, :ids},
               {__MODULE__, :answers}
             )
    end

    refute Distributed.quiescent_mailboxes(%{alive: %{alice: false}, messages: %{alice: []}}, [
             :alice
           ])

    assert_raise ArgumentError, ~r/missing/, fn ->
      GlaPlus.Scenario.new(%{
        name: "unknown_mailbox",
        files: ["test/fixtures/accounting.ex"],
        clients: [alice: {Accounting, :serve, [:all]}],
        finally: [Laws.quiescent_mailboxes([:missing])]
      })
    end
  end

  @tag :tlc
  @tag timeout: 180_000
  test "a dropped answer and a duplicate after the end marker fail different laws" do
    for {mode, failure} <- [
          all: nil,
          drop: "requests_accounted_for/3",
          late: "quiescent_mailboxes/2"
        ] do
      r =
        Check.run(%{
          name: "accounting_#{mode}",
          files: ["test/fixtures/accounting.ex"],
          nodes: [left: [:alice], right: [:bob]],
          clients: [
            alice: {Accounting, :request, [{:pid, :bob}]},
            bob: {Accounting, :serve, [mode]}
          ],
          keep_alive: [:alice],
          finally: [
            Laws.requests_accounted_for({Accounting, :requests}, {Accounting, :answers}),
            Laws.quiescent_mailboxes([:alice])
          ]
        })

      if failure do
        assert r.kind == :counterexample and r.property == "GlaPlus.Laws.Distributed." <> failure,
               Check.format(r)
      else
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end
    end
  end
end
