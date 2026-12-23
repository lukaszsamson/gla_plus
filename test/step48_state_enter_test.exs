defmodule GlaPlus.Step48StateEnterTest do
  @moduledoc """
  gen_statem state enter calls (`callback_mode` with `:state_enter`), with
  state functions and with `handle_event/4`: after `init/1` and after
  every change of state, with a state timeout asked for in the enter
  call, and an enter call that tries to change the state. Results are
  compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.Enter, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/enter.ex")
    :ok
  end

  defp run(fun, exits) do
    r =
      Check.run(%{
        name: "enter_#{fun}",
        files: ["test/fixtures/enter.ex"],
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
        light: [],
        one: [],
        # (an error of gen_statem's: the reason has a stack trace)
        bad: [spawned1: {{:bad_state_enter_return_from_state_function, {:next_state, :c, 0}}, []}]
      ] do
    if fun not in [:bad], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's" do
      expected = beam(unquote(fun))
      {r, results} = run(unquote(fun), unquote(Macro.escape(exits)))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end
end
