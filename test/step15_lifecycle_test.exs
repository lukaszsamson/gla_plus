defmodule GlaPlus.Step15LifecycleTest do
  @moduledoc """
  Links, exit signals, trap_exit, monitors and timers. For each case the
  model's set of final outcomes is asserted exactly, and every outcome seen
  on the BEAM over repeated runs must be one of them.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.LifecycleClient, Fix.Watcher, Fix.Worker]}

  setup_all do
    Loader.compile_file("test/fixtures/lifecycle.ex")
    :ok
  end

  defp model(mode, fun, roles) do
    args = Enum.map(roles, &{:pid, &1})

    r =
      Check.run(%{
        name: "lifecycle_#{mode}_#{fun}",
        files: ["test/fixtures/lifecycle.ex"],
        servers: [watcher: {Fix.Watcher, mode}, worker: {Fix.Worker, nil}],
        clients: [c1: {Fix.LifecycleClient, fun, args}],
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 200, max_timer_fires: 1},
        props: "scenarios/results_props.tla",
        observe: true,
        allow_crash: true
      })

    assert r.kind in [:pass, :inconclusive], Check.format(r)
    assert r.kind == :pass or r.reason =~ "vacuous", Check.format(r)

    for obs <- r.terminals do
      case Value.get(obs, {:mv, "c1"}) do
        ["ok", v] -> {:ok, Value.to_elixir(v)}
        # exit reasons of a failed call are simpler in the model
        ["exit", _] -> :exit
      end
    end
    |> Enum.sort()
  end

  defp beam(mode, fun, roles) do
    for _ <- 1..40, uniq: true do
      {:ok, watcher} = GenServer.start(Fix.Watcher, mode)
      {:ok, worker} = GenServer.start(Fix.Worker, nil)

      args =
        Enum.map(roles, fn
          :watcher -> watcher
          :worker -> worker
        end)

      result =
        try do
          {:ok, apply(Fix.LifecycleClient, fun, args)}
        catch
          :exit, _ -> :exit
        end

      for p <- [watcher, worker], Process.alive?(p), do: Process.exit(p, :kill)
      result
    end
  end

  both = [:watcher, :worker]

  for {mode, fun, roles, expected} <- [
        # a monitor reports the death and its reason
        {:monitor, :watch_then_crash, both, [ok: [], ok: [down: :boom]]},
        {:monitor, :watch_then_stop, both, [ok: [], ok: [down: :normal]]},
        {:monitor, :crash_then_watch, both, [ok: [], ok: [down: :boom], ok: [down: :noproc]]},
        # a linked process that traps exits gets a message
        {:trap, :watch_then_crash, both, [ok: [], ok: [exit: :boom]]},
        {:trap, :watch_then_stop, both, [ok: [], ok: [exit: :normal]]},
        {:trap, :crash_then_watch, both, [ok: [], ok: [exit: :boom], ok: [exit: :noproc]]},
        {:trap, :unlink_then_crash, both, [ok: []]},
        # one that does not is killed, unless the reason is normal
        {:link, :watch_then_crash, both, [:exit, :exit, ok: []]},
        {:link, :watch_then_stop, both, [ok: []]},
        # a caller of a server that dies in the callback exits
        {:trap, :call_crashing, [:worker], [:exit]},
        # a timer fires at any moment, or never within the budget
        {:trap, :remind, [:watcher], [ok: [], ok: [:tick]]},
        {:trap, :remind_and_forget, [:watcher], [ok: {false, [:tick]}, ok: {true, []}]},
        {:trap, :kill, [:worker], [ok: false]}
      ] do
    if {mode, fun} not in [monitor: :watch_then_crash, link: :watch_then_crash, trap: :remind],
      do: @tag(:full)

    test "#{mode}: #{fun}" do
      outcomes = model(unquote(mode), unquote(fun), unquote(roles))
      assert outcomes == Enum.sort(unquote(Macro.escape(expected)))

      seen = beam(unquote(mode), unquote(fun), unquote(roles))
      assert seen -- outcomes == [], "the BEAM showed #{inspect(seen -- outcomes)}"
    end
  end

  test "a timer that would fire beyond the budget stays pending" do
    r =
      Check.run(%{
        name: "lifecycle_timer_budget",
        files: ["test/fixtures/lifecycle.ex"],
        servers: [watcher: {Fix.Watcher, :trap}, worker: {Fix.Worker, nil}],
        clients: [c1: {Fix.LifecycleClient, :remind, [{:pid, :watcher}]}],
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 200, max_timer_fires: 0},
        props: "scenarios/results_props.tla",
        observe: true
      })

    assert r.kind == :pass, Check.format(r)
    assert [obs] = r.terminals
    assert ["ok", v] = Value.get(obs, {:mv, "c1"})
    assert Value.to_elixir(v) == []
    assert Enum.any?(r.assumptions, &(&1 =~ "max_timer_fires"))
  end
end
