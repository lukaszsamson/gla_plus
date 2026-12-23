defmodule GlaPlus.Step39DynamicSupervisorTest do
  @moduledoc """
  `DynamicSupervisor`: Elixir's own module, translated from source and run
  as the callback module of a GenServer started during the run. Results
  are compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.DynSup, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/dynsup.ex")
    :ok
  end

  defp run(fun, exits) do
    r =
      Check.run(%{
        name: "dynsup_#{fun}",
        files: ["test/fixtures/dynsup.ex"],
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

  for {fun, exits} <- [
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
      ] do
    if fun not in [:start, :gives_up], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's" do
      expected = beam(unquote(fun))
      {r, results} = run(unquote(fun), unquote(exits))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  test "a child that fails is a crash unless the scenario expects it" do
    {r, _} = run(:restart, [])
    assert r.kind == :counterexample and r.property == "NoCrash"
  end
end
