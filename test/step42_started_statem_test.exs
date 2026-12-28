defmodule GlaPlus.Step42StartedStatemTest do
  @moduledoc """
  A gen_statem started during the run (`:gen_statem.start_link/3,4`): by
  its own `start_link`, by name, and as the child of a supervisor that
  starts it again. Results are compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias Fix.DynSm, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/dyn_statem.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "dynsm",
    files: ["test/fixtures/dyn_statem.ex"],
    keep_alive: [:c1],
    clock: :quiet,
    timer_budgets: %{idle: 0},
    bounds: %{max_mailbox: 4, min_int: -100, max_int: 5000, max_spawns: 5}
  }

  # what the function ends with on the BEAM, in a process of its own
  defp beam(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(D, fun, [])}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
    end
  end

  cases = [
    start: [],
    named: [],
    refused: [spawned2: :failed],
    supervised: [spawned2: :crashed],
    stop: [],
    sup_stop: []
  ]

  for {fun, group} <- ModelBatch.functions(cases, :stop) do
    if fun != :stop, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, D, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end
end
