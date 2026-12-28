defmodule GlaPlus.Step40TaskTest do
  @moduledoc """
  `Task`, `Task.Supervised` and `Task.Supervisor`: Elixir's own modules,
  translated from source. A task is a process started during the run; its
  reply goes to a monitor reference that is an alias of the caller.
  Results are compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias GlaPlus.TLC.Value
  alias Fix.Task, as: T

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [T, Fix.Task.Srv]}

  setup_all do
    Loader.compile_file("test/fixtures/task.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "task",
    files: ["test/fixtures/task.ex"],
    keep_alive: [:c1],
    clock: :quiet,
    timer_budgets: %{idle: 0},
    bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 5}
  }

  defp run(fun, extra) do
    r =
      Check.run(
        Map.merge(@scenario, %{
          name: "task_#{fun}",
          props: "scenarios/results_props.tla",
          observe: true
        })
        |> Map.merge(extra)
      )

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
  defp beam(fun, args \\ []) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(T, fun, args)}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
    end
  end

  cases = [
    async: [],
    mfa: [],
    two: [],
    many: [],
    crash: [spawned1: :boom, c1: :boom],
    crash_trapped: [spawned1: :boom],
    start: [],
    start_link: [],
    yield: [],
    shutdown: [spawned1: :killed],
    supervised: [],
    supervised_nolink: [spawned2: :boom],
    supervised_child: []
  ]

  for {fun, group} <- ModelBatch.functions(cases, :crash_trapped) do
    if fun not in [:crash_trapped], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, T, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  defp with_server(fun) do
    {:ok, srv} = GenServer.start(Fix.Task.Srv, 0)
    on_beam = beam(fun, [srv])
    GenServer.stop(srv)

    {r, results} =
      run(fun, %{
        servers: [srv: {Fix.Task.Srv, 0}],
        clients: [c1: {T, fun, [{:pid, :srv}]}]
      })

    {on_beam, r, results}
  end

  @tag :full
  test "two tasks call one server: whatever the order, one result" do
    {on_beam, r, results} = with_server(:with_server)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [on_beam] and on_beam == 3
  end

  test "two tasks that read and then write: one update can be lost" do
    {on_beam, r, results} = with_server(:lost_update)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [1, 2]
    assert on_beam in results
  end
end
