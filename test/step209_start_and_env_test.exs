defmodule GlaPlus.Step209StartAndEnvTest do
  # Start options that OTP passes over, GenServer.start_link as the start of
  # a child, app_env:, phash2 of constants (test/fixtures/start_and_env.ex):
  # the model gives what the BEAM gives for the same function, or stops.
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelBatch, RealRuns, Replay, Scenario}
  alias Fix.StartAndEnv, as: Fix
  @compile {:no_warn_undefined, [Fix]}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @fixture "test/fixtures/start_and_env.ex"
  @env [gla_step209: [limit: 10, none: nil, nested: %{"a" => [1, {:b, :c}]}]]

  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)
    GlaPlus.Loader.compile_file(@fixture)
    for {app, pairs} <- @env, {k, v} <- pairs, do: Application.put_env(app, k, v)

    on_exit(fn ->
      for {k, _} <- @env[:gla_step209], do: Application.delete_env(:gla_step209, k)
    end)

    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "start_and_env",
    files: [@fixture],
    keep_alive: [:c1],
    app_env: @env,
    bounds: %{max_int: 300_000_000, max_spawns: 4, max_stack: 40}
  }

  defp run(fun, extra \\ []),
    do:
      ModelBatch.single(Map.merge(@scenario, Map.new(extra)), Fix, fun, extra[:expect_exit] || [])

  defp beam(fun) do
    RealRuns.alone(fn ->
      {pid, ref} = spawn_monitor(fn -> exit({:value, apply(Fix, fun, [])}) end)
      assert_receive {:DOWN, ^ref, :process, ^pid, {:value, value}}, 5_000
      value
    end)
  end

  cases = [
    :pairs,
    :others,
    :beside_a_name,
    :erlang_name,
    :erlang_two_names,
    :statem,
    :child,
    :named_child,
    :dynamic_child,
    :env,
    :erlang_env,
    :computed_env,
    :constants
  ]

  for {fun, group} <- ModelBatch.functions(cases, :child) do
    if fun != :child, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, Fix, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  @tag :full
  test "a child started by GenServer.start_link is started again" do
    {r, results} = run(:restarted, clock: :quiet, expect_exit: [spawned2: :killed])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [beam(:restarted)]
  end

  for {fun, text} <- [
        hibernate_after: "GenServer.start with the option hibernate_after is not modelled",
        debug: "GenServer.start with the option debug is not modelled",
        name_and_atom: "the option name beside one that is no pair",
        missing_env: "Application.fetch_env! of a key that app_env: has no value for",
        put_env: "Application.put_env/3",
        computed: ":erlang.phash2 into more than one bucket, of a term that is not written out"
      ] do
    @tag :full
    test "#{fun} stops the check, which says why" do
      {r, _} = run(unquote(fun))
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ unquote(text)
    end
  end

  test "what app_env: does not have is a default, and an assumption of the result" do
    {r, results} = run(:defaults, app_env: [])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [beam(:defaults)]

    for call <- ["Application.get_env(:gla_no_app, :a)", "Application.fetch_env(:gla_no_app, :b)"],
        do: assert(Enum.any?(r.assumptions, &(&1 =~ call <> ": app_env: has no value")))
  end

  test "app_env: is checked, and a scenario with it is not replayed" do
    base = Map.put(@scenario, :clients, c1: {Fix, :env, []})

    for bad <- [[:a], [a: 1], [a: [{"k", 1}]], [a: [k: 1, k: 2]], [a: [k: self()]], %{a: []}] do
      assert_raise ArgumentError, ~r/app_env:/, fn -> Scenario.new(%{base | app_env: bad}) end
    end

    assert_raise ArgumentError, ~r/replay is for scenarios without app_env:/, fn ->
      Replay.script(%Check{kind: :counterexample, trace: []}, Scenario.new(base))
    end
  end
end
