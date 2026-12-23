defmodule GlaPlus.Step57AsyncStreamTest do
  @moduledoc """
  `Task.async_stream/3,5` as the model has it
  (`GlaPlus.Models.TaskStream`, which follows `Task.Supervised.stream/7`):
  a process between the caller and the tasks (spawned1 here) starts
  them, at most `max_concurrency` at a time. Results are compared with
  the BEAM. More of it in step 58.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.AS, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/async_stream.ex")
    :ok
  end

  defp run(fun, exits) do
    r =
      Check.run(%{
        name: "as_#{fun}",
        files: ["test/fixtures/async_stream.ex"],
        props: "scenarios/results_props.tla",
        observe: true,
        clients: [c1: {D, fun, []}],
        keep_alive: [:c1],
        expect_exit: exits,
        clock: :quiet,
        timer_budgets: %{idle: 0},
        bounds: %{max_mailbox: 8, min_int: 0, max_int: 5000, max_spawns: 5}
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
        basic: [],
        mapped: [],
        mfa: [],
        with_server: [],
        take_one: [],
        unordered: [],
        exit_trapped: [spawned2: :boom],
        exit_kills: [spawned2: :boom, spawned1: :boom, c1: :boom],
        one_at_a_time: []
      ] do
    if fun not in [:take_one], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's" do
      expected = beam(unquote(fun))
      {r, results} = run(unquote(fun), unquote(exits))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  test "two tasks that read and then write a counter: an update can be lost" do
    {r, results} = run(:lost_update, [])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [1, 2]
    assert beam(:lost_update) in results
  end

  test "max_concurrency left out needs System.schedulers_online/0 stubbed, and says so" do
    Loader.compile_file("test/fixtures/async_stream.ex")

    r =
      Check.run(%{
        name: "as_default",
        files: ["test/fixtures/async_stream.ex"],
        clients: [c1: {D, :default_concurrency, []}],
        bounds: %{max_mailbox: 8, min_int: 0, max_int: 50}
      })

    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "schedulers_online"
  end
end
