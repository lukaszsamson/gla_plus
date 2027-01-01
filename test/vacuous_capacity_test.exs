defmodule GlaPlus.VacuousCapacityTest do
  # Laws.bounded_concurrency/2 and Laws.waiters_released/2 in a check in which
  # no operation was ever active, or nobody ever waited: no pass.
  use ExUnit.Case, async: true
  alias Fix.Exclusive
  alias Fix.VacuousCapacity, as: V
  alias GlaPlus.{Check, Laws, Scenario}
  alias GlaPlus.Laws.Distributed

  @moduletag timeout: 300_000
  @nobody {V, :nobody}
  @active {Exclusive, :active}
  @no_operation "GlaPlus.Laws.bounded_concurrency/2 saw no active operation, in any state (invariants:): Fix.VacuousCapacity.nobody returned [] every time"
  @no_waiter "GlaPlus.Laws.waiters_released/2 saw no waiter, at any end of a run (finally:): Fix.VacuousCapacity.nobody returned [] every time"

  defp scenario(name, more) do
    Map.merge(
      %{
        name: "vacuous_capacity_#{name}",
        files: ["test/fixtures/exclusive_execution.ex", "test/fixtures/vacuous_capacity.ex"],
        servers: [ledger: {Exclusive, []}],
        clients: [alice: {Exclusive, :run, [{:pid, :ledger}, :slot, true]}]
      },
      Map.new(more)
    )
  end

  defp run(name, more), do: Check.run(scenario(name, more))

  defp not_covered(r, reason) do
    assert {r.kind, r.reason} == {:not_covered, reason}, Check.format(r)
    assert r.exhaustive
    assert Check.format(r) =~ "NOT COVERED  "
  end

  describe "in the model" do
    @describetag :tlc
    @describetag :full

    test "no operation was ever active" do
      law = Laws.bounded_concurrency(@nobody, 1)
      not_covered(run("idle", invariants: [law]), "vacuous: " <> @no_operation)

      # (of two pools the one that was never used)
      r = run("one_idle", invariants: [Laws.bounded_concurrency(@active, 1), law])
      not_covered(r, "vacuous: " <> @no_operation)
    end

    test "nobody ever waited" do
      law = Laws.waiters_released(@nobody, @nobody)
      not_covered(run("no_waiter", finally: [law]), "vacuous: " <> @no_waiter)

      r = run("both", finally: [law], invariants: [Laws.bounded_concurrency(@nobody, 1)])
      not_covered(r, "vacuous: #{@no_operation}; and #{@no_waiter}")

      # as an invariant: in any state
      r = run("no_waiter_ever", invariants: [law])
      assert r.kind == :not_covered, Check.format(r)
      assert r.reason =~ "waiters_released/2 saw no waiter, in any state (invariants:): "
    end

    test "one active operation, or one end with a waiter, is enough, and costs no states" do
      choice = [clients: [alice: {V, :either, []}]]
      waiters = [finally: [Laws.waiters_released({V, :waited}, {V, :released})]]

      for {name, scenario, law} <- [
            {"active", [], [invariants: [Laws.bounded_concurrency(@active, 1)]]},
            {"waited", choice, waiters}
          ] do
        r = run(name, scenario ++ law)
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        none = run(name <> "_none", scenario)
        assert r.stats.distinct == none.stats.distinct
      end
    end

    test "a limit of 0 asks that nothing is ever active" do
      r = run("zero", invariants: [Laws.bounded_concurrency(@nobody, 0)])
      assert r.kind == :pass, Check.format(r)
      r = run("zero_active", invariants: [Laws.bounded_concurrency(@active, 0)])
      assert r.kind == :counterexample, Check.format(r)
    end

    test "in random runs it is one of the limits" do
      law = Laws.bounded_concurrency(@nobody, 1)
      r = run("random", invariants: [law], search: {:random, runs: 20, depth: 60, seed: 1})
      assert r.kind == :no_violation_found, Check.format(r)
      assert "vacuous: #{@no_operation} in these random runs" in r.limits
    end
  end

  test "bounded_concurrency is refused where the operations are over" do
    law = Laws.bounded_concurrency(@active, 1)
    assert %Scenario{} = Scenario.new(scenario("always", invariants: [law]))

    for more <- [[finally: [law]], [cover_finally: [full: law]]] do
      assert_raise ArgumentError, ~r/bounded_concurrency: use it in invariants:/, fn ->
        Scenario.new(scenario("finally", more))
      end
    end
  end

  test "what the laws had to check in a state" do
    listed = {__MODULE__, :list}

    for {list, found} <- [{[], :none}, {[:a], :compared}] do
      assert Distributed.concurrency_compared(%{list: list}, listed, 1) == found
      assert Distributed.waiters_compared(%{list: list}, listed, @nobody) == found
    end

    assert_raise ErlangError, fn ->
      Distributed.waiters_compared(%{list: nil}, listed, listed)
    end
  end

  def list(view), do: view.list
end
