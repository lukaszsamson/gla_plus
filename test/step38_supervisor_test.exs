defmodule GlaPlus.Step38SupervisorTest do
  @moduledoc """
  Supervisors: OTP's own `supervisor.erl` (and Elixir's `Supervisor` on
  top of it), translated from source and run as the callback module of a
  GenServer started during the run. Results are compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.Sup, as: S

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [S]}

  setup_all do
    Loader.compile_file("test/fixtures/sup.ex")
    :ok
  end

  defp run(fun, exits) do
    r =
      Check.run(%{
        name: "sup_#{fun}",
        files: ["test/fixtures/sup.ex"],
        props: "scenarios/results_props.tla",
        observe: true,
        clients: [c1: {S, fun, []}],
        keep_alive: [:c1],
        expect_exit: exits,
        # the supervisor reads the time when it restarts a child, and sets
        # a timer to hibernate when it is idle (held: it never fires)
        clock: :quiet,
        timer_budgets: %{idle: 0},
        bounds: %{max_mailbox: 4, min_int: -100, max_int: 5000, max_spawns: 5}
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
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(S, fun, [])}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
    end
  end

  for {fun, exits} <- [
        erl: [],
        elixir: [],
        children: [],
        gives_up: [spawned2: :crashed],
        shutdown: [],
        all: [spawned2: :crashed]
      ] do
    if fun not in [:children], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's" do
      expected = beam(unquote(fun))
      {r, results} = run(unquote(fun), unquote(exits))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  test "a crashed worker is started again; a call right after the crash meets either" do
    # (on the BEAM the supervisor is usually faster than the caller)
    assert beam(:restart) in [{:crashed, 5}, {:crashed, :noproc}]
    {r, results} = run(:restart, spawned2: :crashed)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [{:crashed, 5}, {:crashed, :noproc}]
  end
end
