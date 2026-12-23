defmodule GlaPlus.Step58Review8Test do
  @moduledoc """
  Review round 8, each case run on the BEAM first.

  `Task.async_stream` at its edges: a lazy input is taken one element at
  a time, `max_concurrency: 0` raises, a finite timeout ends the caller
  (or, with `on_timeout: :kill_task`, the task), a caller that traps
  exits and is killed takes its tasks along; and the streams of
  `Task.Supervisor`.

  An alias message that a call's receive has passed is not lost when
  the alias ends.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.R8, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/review8.ex")
    :ok
  end

  defp run(fun, exits) do
    r =
      Check.run(%{
        name: "r8_#{fun}",
        files: ["test/fixtures/review8.ex"],
        props: "scenarios/results_props.tla",
        observe: true,
        clients: [c1: {D, fun, []}],
        keep_alive: [:c1],
        expect_exit: exits,
        clock: :quiet,
        timer_budgets: %{idle: 0},
        bounds: %{max_mailbox: 8, min_int: 0, max_int: 5000, max_spawns: 7}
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
        lazy_take: [],
        zero: [],
        timeout: [spawned2: :killed],
        kill_task: [spawned2: :killed],
        infinity: [],
        zip: [spawned2: :boom],
        alias_call: [],
        alias_start: [],
        orphan: [spawned2: :killed, spawned3: :killed, spawned4: :killed],
        sup_stream: [spawned6: :boom],
        six: []
      ] do
    if fun not in [:alias_start], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's" do
      expected = beam(unquote(fun))
      {r, results} = run(unquote(fun), unquote(exits))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  test "a finite timeout with timers that never fire is inconclusive and says why, not a deadlock" do
    Loader.compile_file("test/fixtures/review8.ex")

    r =
      Check.run(%{
        name: "r8_timeout_no_clock",
        files: ["test/fixtures/review8.ex"],
        clients: [c1: {D, :timeout, []}],
        keep_alive: [:c1],
        bounds: %{max_mailbox: 8, min_int: 0, max_int: 5000, max_spawns: 7, max_timer_fires: 0}
      })

    assert r.kind == :inconclusive, Check.format(r)
    assert Check.format(r) =~ "a timer was pending and a process is still waiting"
    refute Check.format(r) =~ "Deadlock"
  end
end
