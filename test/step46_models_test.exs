defmodule GlaPlus.Step46ModelsTest do
  @moduledoc """
  `Registry`, `:pg` and the locks of `:global` as the model has them
  (`GlaPlus.Models`: Elixir code over operations of the kernel, read by
  the compiler in place of the library's own). Results are compared with
  the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch, RealRuns, TwoNodes}
  alias Fix.Mod, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/models.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "models",
    files: ["test/fixtures/models.ex"],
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

  cases = [:registry, :registry_down, :duplicate, :via_name, :via_noproc, :global_lock]

  for {fun, group} <- ModelBatch.functions(cases, :registry) do
    if fun != :registry, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, D, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)

      # (a lookup right after the DOWN of the key's owner: the registry
      # hears of the end by a message of its own, so the entry is still
      # there in some runs, on the BEAM about 1 in 130; step 40. The entry
      # has the pid of a process that has ended, which is compared by its
      # place: step 211)
      expected = TwoNodes.norm(expected)
      results = Enum.map(results, &TwoNodes.norm/1)

      case unquote(fun == :registry_down) do
        true ->
          assert expected in results and length(results) == 2,
                 "the BEAM gave #{inspect(expected)}, the model has #{inspect(results)}"

        false ->
          assert results == [expected]
      end
    end
  end

  # the scope removes a member that has ended some time after its death
  test "pg: a member that has ended may still be listed for a while" do
    expected = beam(:pg)
    {r, results} = run(:pg, [])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert expected in results

    assert results == [
             {true, false, [:g], :ok, :not_joined, []},
             {true, true, [:g], :ok, :not_joined, []}
           ]
  end
end
