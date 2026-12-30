defmodule GlaPlus.DelegatedCallTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Check
  alias Fix.DelegatedCall, as: Fix
  @moduletag :tlc
  @file_ "test/fixtures/delegated_call.ex"

  setup_all do
    GlaPlus.Loader.compile_file(@file_)
    :ok
  end

  defp check(mode, signals, opts \\ %{}) do
    scenario = %{
      name: "delegated_#{mode}_#{signals}",
      files: [@file_],
      servers: [srv1: {Fix, :ok}, srv2: {Fix, mode}],
      clients: [alice: {Fix, :run, [{:pid, :srv1}, {:pid, :srv2}]}],
      async_signals: signals,
      checks: [:one_outcome],
      bounds: %{max_spawns: 1, max_stack: 30}
    }

    Check.run(Map.merge(scenario, opts))
  end

  defp beam(mode) do
    {:ok, a} = GenServer.start(Fix, :ok)
    {:ok, b} = GenServer.start(Fix, mode)

    try do
      Task.await(Task.async(Fix, :run, [a, b]))
    after
      Process.exit(a, :kill)
      Process.exit(b, :kill)
    end
  end

  for {mode, signals} <- [plain: false, plain: :all, later: false, later: :all] do
    @tag :full
    test "a delegated #{mode} reply breaks the apparent cycle with async_signals: #{signals}" do
      assert beam(unquote(mode)) == :done
      r = check(unquote(mode), unquote(signals))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [%{alice: {:ok, :done}}] = r.terminals
    end
  end

  for mode <- [:monitor, :reason, :heir] do
    @tag :full
    test "a delegated reply survives an exit through #{mode}" do
      assert beam(unquote(mode)) == :done

      r = check(unquote(mode), :all, %{bounds: %{max_spawns: 2, max_stack: 30}})
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [%{alice: {:ok, :done}}] = r.terminals
    end
  end

  @tag :full
  test "a timer can answer a caller whose name is registered after the cycle forms" do
    assert beam(:named_timer) == :done

    r =
      check(:named_timer, false, %{
        clock: :quiet,
        bounds: %{max_int: 250, max_spawns: 1, max_stack: 30}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert [%{alice: {:ok, :done}}] = r.terminals
  end

  @tag :full
  test "replying to one of two simultaneous cycles leaves the other waiting" do
    r =
      check(:pair, false, %{
        clock: :quiet,
        checks: [],
        servers: [
          a1: {Fix, :ok},
          a2: {Fix, {{:pid, :helper}, :first}},
          b1: {Fix, :ok},
          b2: {Fix, {{:pid, :helper}, :second}}
        ],
        clients: [
          alice: {Fix, :run, [{:pid, :a1}, {:pid, :a2}]},
          bob: {Fix, :run, [{:pid, :b1}, {:pid, :b2}]},
          helper: {Fix, :pair, []}
        ]
      })

    assert {r.kind, r.property} == {:counterexample, "NoWaitCycle"}, Check.format(r)
    assert Enum.count(r.trace, &(&1.text =~ "with :callback")) == 2, Check.format(r)
    assert Enum.any?(r.trace, &(&1.proc == "helper" and &1.text =~ "false")), Check.format(r)
  end

  @tag :full
  test "wait graph delimiters and internal labels in a server state are ordinary data" do
    state = {:"GLA_TO ", :GLA_WAIT_MANY, :GlaWaitAnswered}
    r = check(:strand, false, %{checks: [], servers: [srv1: {Fix, state}, srv2: {Fix, :strand}]})
    assert {r.kind, r.property} == {:counterexample, "NoWaitCycle"}, Check.format(r)
    raw = File.read!(Path.join(r.dir, "MC.out"))
    assert GlaPlus.TLC.Output.outcome(raw) == {:invariant, "NoWaitCycle"}
    assert raw =~ ~s("GlaWaitAnswered")
  end

  @tag :full
  test "a sampled run does not ask whether the helper answers" do
    r = check(:later, false, %{checks: [], search: {:random, runs: 16, depth: 60, seed: 7}})
    assert r.kind == :no_violation_found, Check.format(r)
    refute r.exhaustive
    # (it found no cycle that nobody can answer. Whether one that somebody
    # can will be takes all the states behind it.)
    assert [{"MC", _}] = r.stats.tlc_runs
  end

  @tag :full
  test "a helper that could reply can also abandon the caller" do
    r = check(:race, false)
    assert {r.kind, r.property} == {:counterexample, "NoWaitCycle"}, Check.format(r)
    assert Enum.any?(r.trace, &(&1.proc == "spawned1" and &1.text =~ "false"))
  end

  @tag :full
  test "a runnable helper can keep the tag forever without answering" do
    # The other choice succeeds, and the loop prevents TLC from finding
    # a deadlock. Only the wait-cycle check detects this branch.
    r = check(:strand, false, %{checks: []})
    assert {r.kind, r.property} == {:counterexample, "NoWaitCycle"}, Check.format(r)
    assert Enum.any?(r.trace, &(&1.proc == "spawned1" and &1.text =~ "false"))
  end

  @tag :full
  test "the follow-up does not excuse a different violation" do
    r = check(:later, false, %{finally: [{Fix, :never}]})
    assert r.kind == :counterexample and r.property =~ "never", Check.format(r)

    assert {:invariant, "GlaElixir" <> _} =
             r.dir |> Path.join("MC.out") |> File.read!() |> GlaPlus.TLC.Output.outcome()
  end

  @tag :full
  test "a helper that has the tag and waits for ever: everything rests" do
    # (the cycle alone does not say so: the helper could answer)
    r = check(:blocked, :all)
    assert {r.kind, r.property} == {:counterexample, "Deadlock"}, Check.format(r)
  end

  for mode <- [:wrong_tag, :wrong_pid] do
    @tag :full
    test "a #{mode} helper does not hide a cycle" do
      r = check(unquote(mode), :all)
      assert {r.kind, r.property} == {:counterexample, "NoWaitCycle"}, Check.format(r)
    end
  end
end
