defmodule GlaPlus.Step44SupervisorSurfaceTest do
  @moduledoc """
  The rest of the supervisor surface, from OTP's own source: children
  added, terminated, restarted and deleted while the supervisor runs,
  `rest_for_one`, `simple_one_for_one`. Results are compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.SupMore, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/sup_more.ex")
    :ok
  end

  defp run(fun, exits) do
    r =
      Check.run(%{
        name: "supmore_#{fun}",
        files: ["test/fixtures/sup_more.ex"],
        props: "scenarios/results_props.tla",
        observe: true,
        clients: [c1: {D, fun, []}],
        keep_alive: [:c1],
        expect_exit: exits,
        clock: :quiet,
        timer_budgets: %{idle: 0},
        bounds: %{max_mailbox: 4, min_int: -100, max_int: 5000, max_spawns: 7}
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
        start_child: [],
        terminate_restart_delete: [],
        rest_for_one: [spawned3: :crashed],
        simple_one_for_one: []
      ] do
    if fun not in [:terminate_restart_delete], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's" do
      expected = beam(unquote(fun))
      {r, results} = run(unquote(fun), unquote(exits))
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
