defmodule GlaPlus.CleanupLawsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Scenario}
  alias Fix.CleanupLaws
  @compile {:no_warn_undefined, CleanupLaws}

  @resources [:monitors, :timers, :workers]
  @fixture "test/fixtures/cleanup_laws.ex"

  defp scenario(mode, resources) do
    %{
      name: "cleanup_#{mode}_#{hd(resources)}",
      files: [@fixture],
      clients: [owner: {CleanupLaws, :run, [mode, true]}],
      keep_alive: [:owner],
      clock: :quiet,
      expect_exit: [spawned1: :killed],
      bounds: %{max_int: 5000, max_spawns: 2},
      invariants: [Laws.cleanup_on_return(:owner, resources)],
      cover: [busy: Laws.resources_in_use(:owner, @resources)],
      cover_finally: [
        cancelled: Laws.result_in(:owner, ok: :cancelled),
        completed: Laws.result_in(:owner, ok: :completed)
      ]
    }
  end

  test "reject misspelled clients, clients that exit, and invalid resource lists" do
    s = scenario(:fixed, @resources)

    assert_raise ArgumentError, ~r/missing/, fn ->
      Scenario.new(%{s | invariants: [Laws.cleanup_on_return(:missing, [:workers])]})
    end

    assert_raise ArgumentError, ~r/keep_alive/, fn ->
      Scenario.new(%{s | keep_alive: []})
    end

    assert_raise ArgumentError, ~r/nonempty selection/, fn ->
      Scenario.new(%{s | invariants: [{Laws.Distributed, :cleanup_on_return, [:owner, []]}]})
    end

    for resources <- [[], [:timer], [:workers, :workers], [:timers | :bad], :all] do
      assert_raise ArgumentError, fn -> Laws.cleanup_on_return(:owner, resources) end
      assert_raise ArgumentError, fn -> Laws.resources_in_use(:owner, resources) end
    end
  end

  test "only requested resource fields are added to the view" do
    s = scenario(:fixed, [:workers])
    plain = %{s | invariants: [], cover: []}

    fields = fn scenario ->
      scenario
      |> Scenario.new()
      |> Check.view_atoms()
      |> Enum.filter(&(&1 in [:gla_monitors, :gla_timers]))
    end

    assert fields.(plain) == []
    assert fields.(%{s | cover: []}) == []

    assert fields.(%{plain | cover: [busy: Laws.resources_in_use(:owner, [:timers])]}) == [
             :gla_timers
           ]

    assert fields.(s) == [:gla_monitors, :gla_timers]
  end

  @tag :full
  @tag :tlc
  test "monitoring a client and sending it a timer leave neither resource on that client" do
    resources = [:monitors, :timers]

    r =
      Check.run(%{
        name: "cleanup_other",
        files: [@fixture],
        clients: [
          owner: {CleanupLaws, :idle, []},
          watcher: {CleanupLaws, :watch, [{:pid, :owner}]}
        ],
        keep_alive: [:owner, :watcher],
        clock: :quiet,
        bounds: %{max_int: 5000},
        invariants: [Laws.cleanup_on_return(:owner, resources)],
        cover: [busy: Laws.resources_in_use(:watcher, resources)]
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  test "on the BEAM, hold the task to force a yield timeout and inspect all three resources" do
    GlaPlus.Loader.compile_file(@fixture)

    for mode <- [:broken, :fixed] do
      {:cancelled, task, timer} = CleanupLaws.race(mode, false)

      try do
        {:monitors, monitors} = Process.info(self(), :monitors)
        assert {:process, task.pid} in monitors == (mode == :broken)
        assert Process.alive?(task.pid) == (mode == :broken)
        assert is_integer(Process.read_timer(timer)) == (mode == :broken)
      after
        Process.cancel_timer(timer)
        if mode == :broken, do: Task.shutdown(task, :brutal_kill)
      end
    end
  end

  @tag :full
  @tag :tlc
  @tag timeout: 180_000
  test "a zero-time yield races completion, with cleanup required at return" do
    for resource <- @resources do
      r = Check.run(scenario(:broken, [resource]))

      assert {r.kind, r.property} ==
               {:counterexample, "GlaPlus.Laws.Distributed.cleanup_on_return/3"},
             Check.format(r)

      assert r.reason =~ ":cancelled", Check.format(r)
    end

    # Task.shutdown/2 can return before its own helper has finished.
    # Require the client's resources gone immediately and every start
    # (including the helper) gone at the end.
    fixed = scenario(:fixed, [:monitors, :timers])
    r = Check.run(Map.put(fixed, :finally, [Laws.cleanup_on_return(:owner, [:workers])]))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end
end
