defmodule GlaPlus.Step206ViaTest do
  @moduledoc """
  A name `{:via, module, name}` with a module other than `Registry`. Of a
  module of the scenario the functions are called, as on the BEAM (step 213,
  `test/step213_via_modules_test.exs`); before, the check stopped, and before
  step 206 the name was nobody's. With any other module (`:global`,
  `PartitionSupervisor`) the check stops as unsupported and says which.
  Names of `Registry` are as before. (Fixture `test/fixtures/via_names.ex`.)
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelBatch, RealRuns}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000
  @fixture "test/fixtures/via_names.ex"

  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)
    Code.compile_file(@fixture)
    :ok
  end

  @scenario %{
    name: "via",
    files: [@fixture],
    keep_alive: [:c1],
    shared_ets: true,
    bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 6, max_stack: 40}
  }

  defp run(fun), do: ModelBatch.single(@scenario, Fix.Via, fun, [])

  defp beam(fun) do
    RealRuns.alone(fn ->
      {pid, ref} = spawn_monitor(fn -> exit({:value, apply(Fix.Via, fun, [])}) end)

      receive do
        {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
        {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
      end
    end)
  end

  # each use, and what the BEAM answers
  uses = [
    call: 1,
    erl_call: 1,
    cast: {:ok, 2},
    erl_cast: {:ok, 2},
    whereis: true,
    whereis_each: [true, true],
    stop: {:ok, nil},
    erl_stop: {:ok, nil},
    terminate: :normal,
    sm_call: 1,
    sm_cast: {:ok, 2},
    sm_stop: {:ok, nil},
    start_link: true,
    erl_start: true,
    sm_start: true,
    agent: true,
    supervisor: true,
    child: true
  ]

  for {fun, answer} <- uses do
    unless fun in [:call, :cast, :whereis, :start_link], do: @tag(:full)

    test "#{fun} with a name of a module of the scenario: the BEAM's answer" do
      assert beam(unquote(fun)) == unquote(Macro.escape(answer))
      {r, results} = run(unquote(fun))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [unquote(Macro.escape(answer))]
    end
  end

  @tag :full
  test "with :global and PartitionSupervisor as the module the check stops" do
    for {fun, module} <- [global: "global", partitions: "PartitionSupervisor"] do
      assert beam(fun) == if(fun == :global, do: 1, else: :not_started)
      {r, _} = run(fun)
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "a :via name of the module #{module}: only Registry", r.reason
    end
  end

  @tag :full
  test "a name of Registry that is no {registry, key} stops the check" do
    assert beam(:odd_key) == :no_clause
    {r, _} = run(:odd_key)
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "neither {registry, key} nor {registry, key, value}"
  end

  # sys:get_state/2 runs from the source of sys.erl and gen.erl, which
  # calls the module's whereis_name/1
  @tag :full
  test ":sys.get_state asks the module, as on the BEAM" do
    {r, results} = run(:get_state)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [1] and beam(:get_state) == 1
  end

  test "names of Registry: the BEAM's answers" do
    {r, results} = run(:registry)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [beam(:registry)]
  end
end
