defmodule GlaPlus.Step44SupervisorSurfaceTest do
  @moduledoc """
  The rest of the supervisor surface, from OTP's own source: children
  added, terminated, restarted and deleted while the supervisor runs,
  `rest_for_one`, `simple_one_for_one`. Results are compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch, RealRuns}
  alias Fix.SupMore, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/sup_more.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "supmore",
    files: ["test/fixtures/sup_more.ex"],
    keep_alive: [:c1],
    clock: :quiet,
    timer_budgets: %{idle: 0},
    bounds: %{max_mailbox: 4, min_int: -100, max_int: 5000, max_spawns: 7}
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
    start_child: [],
    terminate_restart_delete: [],
    rest_for_one: [spawned3: :crashed],
    simple_one_for_one: []
  ]

  for {fun, group} <- ModelBatch.functions(cases, :terminate_restart_delete) do
    if fun != :terminate_restart_delete, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, D, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  # (more of it in step 57)
  @tag :full
  test "Task.async_stream: the BEAM's outcome" do
    {r, results} = run(:async_stream, [])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [beam(:async_stream)]
  end
end
