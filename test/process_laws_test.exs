defmodule GlaPlus.ProcessLawsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Scenario}

  defp scenario(name, mode, opts) do
    Map.merge(
      %{
        name: "process_laws_#{name}",
        files: ["test/fixtures/process_laws.ex"],
        clients: [pool: {Fix.ProcessLaws, :first, [mode]}]
      },
      Map.new(opts)
    )
  end

  test "reject misspelled processes, empty results and invalid counts" do
    assert_raise ArgumentError, ~r/missing/, fn ->
      Scenario.new(scenario("unknown", :serial, finally: [Laws.result_in(:missing, [:running])]))
    end

    for invalid <- [[], [:done], [:running | :bad], [{:error, :boom}]] do
      assert_raise ArgumentError, fn -> Laws.result_in(:pool, invalid) end
    end

    for n <- [-1, -1..1, 2..0//-1, 0..4//2, 1.5] do
      assert_raise ArgumentError, fn -> Laws.live_workers(n) end
    end

    for opts <- [[skip: -1], [skip: 0, skip: 1], [skip: 0.1], [first: 1]] do
      assert_raise ArgumentError, fn -> Laws.live_workers(1, opts) end
    end
  end

  @tag :full
  @tag :tlc
  @tag timeout: 120_000
  test "launching before the previous worker exits permits overlap and reversed completion" do
    for {name, mode, limit, results, busy, failure} <- [
          {"overlap", :parallel, 1, [:a, :b], 1, "live_workers/4"},
          {"reordered", :parallel, 2, [:a], 2, "result_in/3"},
          {"both", :parallel, 2, [:a, :b], 2, nil},
          {"serial", :serial, 1, [:a], 1, nil}
        ] do
      check =
        scenario(name, mode,
          invariants: [Laws.live_workers(0..limit, skip: 1)],
          cover: [busy: Laws.live_workers(busy, skip: 1)],
          finally: [Laws.live_workers(0), Laws.result_in(:pool, Enum.map(results, &{:ok, &1}))]
        )

      r = Check.run(check)

      if failure do
        assert {r.kind, r.property} == {:counterexample, "GlaPlus.Laws.Distributed." <> failure},
               Check.format(r)
      else
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end
    end
  end
end
