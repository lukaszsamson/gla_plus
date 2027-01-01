defmodule GlaPlus.PrivateMfaTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias Fix.PrivateMfa, as: Fix

  @moduletag :tlc
  @moduletag :full
  @moduletag :capture_log
  @fixture "test/fixtures/private_mfa.ex"
  @scenario %{
    name: "private_mfa",
    files: [@fixture],
    keep_alive: [:c1],
    bounds: %{max_mailbox: 6, max_spawns: 2, max_stack: 60, max_int: 5000}
  }

  setup_all do
    Loader.compile_file(@fixture)
    {:ok, batches: ModelBatch.new()}
  end

  # Check both sides of a failed start or call. The child dies with
  # undef and the caller sees the result of the OTP protocol.
  undef = [spawned1: {:undef, []}]

  cases = [
    :local,
    :dynamic,
    :mixed,
    :variable,
    :private_only,
    :dropped,
    :public_task,
    init_dropped: undef,
    init_server: undef,
    init_machine: undef,
    init_agent: undef,
    get_agent: undef,
    # (Task ends with the error and its stack: the call that failed is in it)
    task: [spawned1: {:undef, [{Fix, :args, [1], []}]}]
  ]

  for {fun, group} <- ModelBatch.functions(cases, nil) do
    test "#{fun} agrees with the BEAM", %{batches: batches} do
      expected = Task.await(Task.async(Fix, unquote(fun), []))

      {r, results} =
        ModelBatch.function(batches, @scenario, Fix, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  for {key, mod} <- [servers: Fix.Server, statems: Fix.Machine] do
    test "private init/1 crashes a configured #{inspect(mod)}" do
      scenario =
        @scenario
        |> Map.put(:clients, c1: {Fix, :local, []})
        |> Map.put(unquote(key), worker1: {unquote(mod), 1})

      r = Check.run(scenario)
      assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
      assert Check.format(r) =~ ":undef"
    end
  end
end
