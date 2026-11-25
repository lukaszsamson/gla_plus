defmodule GlaPlus.Step18CensusTest do
  use ExUnit.Case, async: true

  # The census is run on Elixir's own :logger application: it has
  # gen_event handlers, a GenServer and supervisors.
  setup_all do
    ebin = :code.lib_dir(:logger) |> Path.join("ebin")
    %{results: GlaPlus.Census.collect_all([{"logger", ebin}])}
  end

  test "finds process kinds beyond GenServer", %{results: [app]} do
    kinds = app.rows |> Enum.map(& &1.kind) |> Enum.uniq() |> Enum.sort()
    assert kinds == [:gen_event, :gen_server, :supervisor]

    assert Enum.any?(app.rows, &(&1.module == Logger.Backends.Console and &1.kind == :gen_event))
  end

  test "names the exact call behind each issue and maps it to a feature", %{results: [app]} do
    row = Enum.find(app.rows, &(&1.module == Logger.Backends.Config and &1.entry == {:init, 1}))
    assert {:runtime, "atomics / counters", ":counters.add/3"} in row.local
    assert {:runtime, "atomics / counters"} in Enum.map(row.local, &GlaPlus.Census.feature/1)
  end

  test "the report gives a set of features that reaches 80%", %{results: results} do
    text = GlaPlus.Census.report(results, detail: 2)
    assert text =~ "supervisors not counted"
    assert text =~ ~r/Smallest set found that reaches 80% \(\d+ of \d+\)/
  end
end
