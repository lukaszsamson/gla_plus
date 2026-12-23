defmodule GlaPlus.Step46ModelsTest do
  @moduledoc """
  `Registry`, `:pg` and the locks of `:global` as the model has them
  (`GlaPlus.Models`: Elixir code over operations of the kernel, read by
  the compiler in place of the library's own). Results are compared with
  the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.Mod, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/models.ex")
    :ok
  end

  defp run(fun, exits) do
    r =
      Check.run(%{
        name: "models_#{fun}",
        files: ["test/fixtures/models.ex"],
        props: "scenarios/results_props.tla",
        observe: true,
        clients: [c1: {D, fun, []}],
        keep_alive: [:c1],
        expect_exit: exits,
        clock: :quiet,
        timer_budgets: %{idle: 0},
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 5}
      })

    results =
      for obs <- r.terminals || [] do
        case Value.get(obs, {:mv, "c1"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", v] -> {:exit, Value.to_elixir(v)}
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  # what the function ends with on the BEAM, in a process of its own
  defp beam(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(D, fun, [])}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
    end
  end

  for fun <- [:registry, :registry_down, :duplicate, :via_name, :via_noproc, :global_lock] do
    if fun not in [:registry], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's" do
      expected = beam(unquote(fun))
      {r, results} = run(unquote(fun), [])
      assert r.kind == :pass and r.exhaustive, Check.format(r)

      # (a lookup right after the DOWN of the key's owner: the registry
      # hears of the end by a message of its own, so the entry is still
      # there in some runs, on the BEAM about 1 in 130; step 40)
      case unquote(fun == :registry_down) do
        true -> assert expected in results and length(results) == 2
        false -> assert results == [expected]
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
