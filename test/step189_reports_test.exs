defmodule GlaPlus.Step189ReportsTest do
  @moduledoc """
  Two reports that named the wrong thing (found with
  `campaigns/stdlib_spike`):

    * a feature that the model's own library code does not have was
      reported as a call to `:erlang.nif_error/1` in `GlaPlus.Prelude`
      where that code names it with a local call. It is now named, as
      for the others;
    * `expect_exit` with a name that no process of the scenario has gave
      TLC an unknown operator. It is now an `ArgumentError` that says so.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :capture_log
  @fix Fix.SpawnOptions

  defp scenario(fun, opts \\ []) do
    Map.merge(
      %{
        name: "reports_#{fun}",
        files: ["test/fixtures/spawn_options.ex"],
        clients: [alice: {@fix, fun, []}],
        checks: []
      },
      Map.new(opts)
    )
  end

  for fun <- [:priority, :tagged] do
    test "spawn_opt with an option the model does not have is named (#{fun})" do
      text = unquote(fun) |> scenario() |> Check.run() |> Check.format()
      assert text =~ "UNSUPPORTED  spawn_opt with options other than link and monitor"
      refute text =~ "nif_error"
    end
  end

  test "expect_exit of a process that the scenario does not have" do
    assert_raise ArgumentError, ~r/expect_exit: :spawned1 is no process.*starts no process/, fn ->
      Check.run(scenario(:idle, expect_exit: [spawned1: :killed]))
    end

    assert_raise ArgumentError, ~r/expect_exit: :bob is no process.*its processes: :alice/, fn ->
      Check.run(scenario(:idle, expect_exit: [bob: :killed]))
    end
  end
end
