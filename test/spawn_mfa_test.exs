defmodule GlaPlus.SpawnMFATest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}

  @moduletag :tlc
  @moduletag :capture_log
  @file_ "test/fixtures/spawn_mfa.ex"

  setup_all do
    Loader.compile_file(@file_)
    :ok
  end

  defp same(fun, arg, expected) do
    actual = Task.await(Task.async(fn -> apply(Fix.SpawnMFA, fun, [arg]) end))
    assert actual == expected

    r =
      Check.run(%{
        name: "spawn_mfa_#{fun}_#{arg}",
        files: [@file_],
        clients: [alice: {Fix.SpawnMFA, fun, [arg]}],
        checks: [:one_outcome, :no_stray_messages, :no_leftover_processes],
        bounds: %{max_spawns: 1}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, actual}}]
  end

  test "a bad MFA raises in the caller, including with a tagged monitor" do
    same(:invalid, 0, List.duplicate(:badarg, 6) ++ [:function_clause, :function_clause])
  end

  @tag :full
  test "repeating a tagged monitor delivers one notification" do
    same(:repeated_monitor, :done, :one)
  end

  @tag :full
  test "a malformed option still evaluates the function argument" do
    same(:invalid_options, 1, {:badarg, [:fun]})
  end

  @tag :full
  test "module, function, arguments and monitor tag are evaluated once, before validation" do
    for {valid, result} <- [{true, :ok}, {false, :badarg}] do
      same(:ordered, valid, {result, [:tag, :args, :function, :module]})
    end
  end
end
