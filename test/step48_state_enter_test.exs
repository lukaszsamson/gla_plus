defmodule GlaPlus.Step48StateEnterTest do
  @moduledoc """
  gen_statem state enter calls (`callback_mode` with `:state_enter`), with
  state functions and with `handle_event/4`: after `init/1` and after
  every change of state, with a state timeout asked for in the enter
  call, and an enter call that tries to change the state. Results are
  compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias Fix.Enter, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/enter.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "enter",
    files: ["test/fixtures/enter.ex"],
    keep_alive: [:c1],
    clock: :quiet,
    timer_budgets: %{idle: 0},
    bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 5}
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
    light: [],
    one: [],
    # (an error of gen_statem's: the reason has a stack trace)
    bad: [spawned1: {{:bad_state_enter_return_from_state_function, {:next_state, :c, 0}}, []}]
  ]

  for {fun, group} <- ModelBatch.functions(cases, :bad) do
    if fun != :bad, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, D, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end
end
