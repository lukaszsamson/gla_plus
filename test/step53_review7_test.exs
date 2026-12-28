defmodule GlaPlus.Step53Review7Test do
  @moduledoc """
  Review round 7: programs on which the model and the BEAM disagreed
  (the Registry and pg models, via names, enumeration of a struct, a
  timer for a name). Each is run on the BEAM and in the model.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias GlaPlus.TLC.Value
  alias Fix.R7, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/review7.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "r7",
    files: ["test/fixtures/review7.ex"],
    keep_alive: [:c1],
    clock: :quiet,
    timer_budgets: %{idle: 0},
    bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 5}
  }

  defp run(fun, exits), do: ModelBatch.single(@scenario, D, fun, exits)

  # what the function ends with on the BEAM, in a process of its own
  defp beam(fun) do
    # (the registry of the case before this one is linked to a process that
    # has ended, and ends a moment later: its name must be free)
    registry_gone(200)
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(D, fun, [])}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
    end
  end

  defp registry_gone(0), do: flunk("Fix.R7.Dup of another case is still there")

  defp registry_gone(n) do
    if Process.whereis(Fix.R7.Dup) do
      Process.sleep(5)
      registry_gone(n - 1)
    end
  end

  cases = [
    :dup_update,
    :via_unstarted,
    :via_duplicate,
    :via_call_unstarted,
    :pg_stop,
    :timer_to_name
  ]

  for {fun, group} <- ModelBatch.functions(cases, :timer_to_name) do
    if fun != :timer_to_name, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, D, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  # the BEAM raises Protocol.UndefinedError; the model does not look the
  # implementation up, and must not enumerate the struct as a map
  test "enumeration of a struct stops the check" do
    assert beam(:struct_enum) == :no_protocol
    {r, _} = run(:struct_enum, [])
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "enumeration of a struct"
  end

  @tag :full
  test "two processes start the same registry: one starts it, the other is told" do
    r =
      Check.run(%{
        name: "r7_start_registry",
        files: ["test/fixtures/review7.ex"],
        props: "scenarios/results_props.tla",
        observe: true,
        clients: [
          c1: {D, :start_registry, [{:pid, :c2}]},
          c2: {D, :start_registry, [{:pid, :c1}]}
        ],
        keep_alive: [:c1, :c2],
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 50, max_spawns: 3}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)

    results =
      for obs <- r.terminals do
        for c <- ["c1", "c2"], ["ok", v] = Value.get(obs, {:mv, c}), do: Value.to_elixir(v)
      end

    assert Enum.sort(Enum.uniq(results)) == [
             [{:already, true}, {:started, false}],
             [{:started, false}, {:already, true}]
           ]
  end
end
