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
    # (counters:add/3 was the example here until counters were modelled)
    assert Enum.any?(row.local, &match?({:runtime, _, ":gen_event.notify/2"}, &1))
    refute Enum.any?(row.local, &match?({_, _, ":counters.add/3"}, &1))

    assert {:runtime,
            "GenServer / gen_statem API beyond call, cast, reply (start, stop, whereis, multi_call)"} in Enum.map(
             row.local,
             &GlaPlus.Census.feature/1
           )
  end

  test "the report gives entry points, whole modules and a backlog", %{results: results} do
    text = GlaPlus.Census.report(results, detail: 2)
    assert text =~ "supervisors not counted"
    assert text =~ "Whole modules (every entry point of the module)"
    assert text =~ "By application"
    assert text =~ ~r/Smallest set found that reaches 80% of entry points \(\d+ of \d+ groups\)/
    assert text =~ "read it as a backlog"
  end

  describe "gen_statem" do
    setup do
      dir = Path.join(System.tmp_dir!(), "gla_census_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)

      for {mod, bin} <- GlaPlus.Loader.compile_file("test/fixtures/statem.ex") do
        File.write!(Path.join(dir, "#{mod}.beam"), bin)
      end

      on_exit(fn -> File.rm_rf!(dir) end)
      [app] = GlaPlus.Census.collect_all([{"fixtures", dir}], tests: true)
      %{rows: app.rows}
    end

    test "state functions are entry points in state_functions mode", %{rows: rows} do
      entries = for r <- rows, r.module == Fix.Door, do: r.entry
      assert Enum.sort(entries) == [init: 1, locked: 3, open: 3]
    end

    test "handle_event/4 in handle_event_function mode", %{rows: rows} do
      entries = for r <- rows, r.module == Fix.Light, do: r.entry
      assert Enum.sort(entries) == [handle_event: 4, init: 1]
    end
  end
end
