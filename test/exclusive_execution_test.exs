defmodule GlaPlus.ExclusiveExecutionTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias Fix.Exclusive

  def keys(view), do: view.keys

  test "an empty ledger, distinct keys and a duplicate separated by another key" do
    {mod, fun, [observer]} = Laws.exclusive_execution({__MODULE__, :keys})
    assert apply(mod, fun, [%{keys: []}, observer])
    assert apply(mod, fun, [%{keys: [:a, :b]}, observer])
    refute apply(mod, fun, [%{keys: [:a, :b, :a]}, observer])
    assert_raise ArgumentError, fn -> Laws.exclusive_execution(:worker) end
    assert_raise ErlangError, fn -> apply(mod, fun, [%{keys: :bad}, observer]) end
  end

  @tag :full
  @tag :tlc
  @tag timeout: 120_000
  test "only overlapping calls on the same key break exclusion" do
    for {check, key, cover} <- [
          {false, :a, :busy},
          {false, :b, :together},
          {true, :a, :busy}
        ] do
      ledger = {:pid, :ledger}

      r =
        Check.run(%{
          name: "exclusive_#{check}_#{key}",
          files: ["test/fixtures/exclusive_execution.ex"],
          servers: [ledger: {Exclusive, []}],
          clients: [
            alice: {Exclusive, :run, [ledger, :a, check]},
            bob: {Exclusive, :run, [ledger, key, check]}
          ],
          invariants: [Laws.exclusive_execution({Exclusive, :active})],
          cover: [entered: {Exclusive, cover}],
          finally: [{Exclusive, :idle}]
        })

      if not check and key == :a do
        assert {r.kind, r.property} ==
                 {:counterexample, "GlaPlus.Laws.Distributed.exclusive_execution/2"},
               Check.format(r)
      else
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end
    end
  end
end
