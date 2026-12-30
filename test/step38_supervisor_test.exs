defmodule GlaPlus.Step38SupervisorTest do
  @moduledoc """
  Supervisors: OTP's own `supervisor.erl` (and Elixir's `Supervisor` on
  top of it), translated from source and run as the callback module of a
  GenServer started during the run. Results are compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch, RealRuns}
  alias Fix.Sup, as: S

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [S]}

  setup_all do
    Loader.compile_file("test/fixtures/sup.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "sup",
    files: ["test/fixtures/sup.ex"],
    keep_alive: [:c1],
    # the supervisor reads the time when it restarts a child, and sets
    # a timer to hibernate when it is idle (held: it never fires)
    clock: :quiet,
    timer_budgets: %{idle: 0},
    bounds: %{max_mailbox: 4, min_int: -100, max_int: 5000, max_spawns: 5}
  }

  defp run(fun, exits), do: ModelBatch.single(@scenario, S, fun, exits)

  # what the function ends with on the BEAM, in a process of its own
  defp beam(fun) do
    RealRuns.alone(fn ->
      {pid, ref} = spawn_monitor(fn -> exit({:value, apply(S, fun, [])}) end)

      receive do
        {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
        {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
      end
    end)
  end

  cases = [
    erl: [],
    elixir: [],
    children: [],
    gives_up: [spawned2: :crashed],
    shutdown: [],
    all: [spawned2: :crashed]
  ]

  for {fun, group} <- ModelBatch.functions(cases, :children) do
    if fun != :children, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, S, unquote(fun), unquote(Macro.escape(group)))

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
