defmodule GlaPlus.Step145RepairLawsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias GlaPlus.Laws.Distributed
  alias Fix.RepairLaws

  def reads(history), do: history

  test "versions are per client and key, and equal versions are allowed" do
    fun = {__MODULE__, :reads}
    history = [{:a, :x, 2}, {:a, :y, 1}, {:b, :x, 0}, {:a, :x, 2}]
    assert Distributed.monotonic_reads(history, fun)
    refute Distributed.monotonic_reads(history ++ [{:a, :x, 1}], fun)
    assert_raise ErlangError, fn -> Distributed.monotonic_reads([{:a, :x, nil}], fun) end
  end

  test "compare all observed ends and refuse incomplete comparisons" do
    left = %Check{kind: :pass, elixir_terminals: true, terminals: [:a, :b]}
    assert Laws.repair_equivalent?(left, %{left | terminals: [:b, :a]})
    refute Laws.repair_equivalent?(left, %{left | terminals: [:a]})

    for right <- [
          %{left | terminals: []},
          %{left | exhaustive: false},
          %{left | kind: :not_covered}
        ] do
      assert_raise ArgumentError, fn -> Laws.repair_equivalent?(left, right) end
    end
  end

  defp run(mode, laws) do
    Check.run(%{
      name: "repair_laws_#{mode}_#{length(laws)}",
      files: ["test/fixtures/repair_laws.ex"],
      clients: [replica: {RepairLaws, :repair, [mode]}],
      observe: {RepairLaws, :present},
      finally: laws
    })
  end

  @tag :tlc
  @tag timeout: 240_000
  test "a stale repair resurrects a withdrawn version and rolls back a read" do
    withdrawn = Laws.no_resurrection({RepairLaws, :withdrawn}, {RepairLaws, :present})
    reads = Laws.monotonic_reads({RepairLaws, :reads})
    snapshot = run(:snapshot, [withdrawn, reads])
    journal = run(:journal, [withdrawn, reads])
    stale = run(:stale, [])
    for r <- [snapshot, journal, stale], do: assert(r.kind == :pass, Check.format(r))
    assert Laws.repair_equivalent?(snapshot, journal)
    refute Laws.repair_equivalent?(snapshot, stale)

    for {law, name} <- [{withdrawn, "no_resurrection/3"}, {reads, "monotonic_reads/2"}] do
      r = run(:stale, [law])

      assert r.kind == :counterexample and r.property == "GlaPlus.Laws.Distributed." <> name,
             Check.format(r)
    end
  end
end
