defmodule GlaPlus.Step39DynamicSupervisorTest do
  @moduledoc """
  `DynamicSupervisor`: Elixir's own module, translated from source and run
  as the callback module of a GenServer started during the run. Results
  are compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch, RealRuns}
  alias Fix.DynSup, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/dynsup.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "dynsup",
    files: ["test/fixtures/dynsup.ex"],
    keep_alive: [:c1],
    clock: :quiet,
    timer_budgets: %{idle: 0},
    bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 5}
  }

  defp run(fun, exits), do: ModelBatch.single(@scenario, D, fun, exits)

  # what the function ends with on the BEAM, in a process of its own
  defp beam(fun) do
    RealRuns.alone(fn ->
      {pid, ref} = spawn_monitor(fn -> exit({:value, apply(D, fun, [])}) end)

      receive do
        {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
        {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
      end
    end)
  end

  cases = [
    start: [],
    two: [],
    refused: [spawned3: :failed],
    max_children: [],
    terminate: [],
    restart: [spawned2: :crashed],
    normal: [],
    gives_up: [spawned2: :crashed],
    stop: [],
    under: []
  ]

  for {fun, group} <- ModelBatch.functions(cases, :gives_up) do
    if fun != :gives_up, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, D, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  test "a child that fails is a crash unless the scenario expects it" do
    {r, _} = run(:restart, [])
    assert r.kind == :counterexample and r.property == "NoCrash"
  end
end
