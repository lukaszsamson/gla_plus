defmodule GlaPlus.Step189ReportsTest do
  @moduledoc """
  Two reports that named the wrong thing (found with
  `campaigns/stdlib_spike`):

    * a feature that the model's own library code does not have was
      reported as a call to `:erlang.nif_error/1` in `GlaPlus.Prelude`
      where that code names it with a local call. It is now named, as
      for the others;
    * `expect_exit` with a name that no process of the scenario has gave
      TLC an unknown operator. It is now an `ArgumentError` that says so,
      and a spare process that the code never starts is left out.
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

  # (a monitor with a tag is modelled since step 191)
  for fun <- [:priority] do
    test "spawn_opt with an option the model does not have is named (#{fun})" do
      text = unquote(fun) |> scenario() |> Check.run() |> Check.format()
      assert text =~ "UNSUPPORTED  spawn_opt with options other than link and monitor"
      refute text =~ "nif_error"
    end
  end

  test "expect_exit of a name that no process of the scenario can have" do
    assert_raise ArgumentError, ~r/expect_exit: :bob is not a process of the scenario/, fn ->
      Check.run(scenario(:idle, expect_exit: [bob: :killed]))
    end

    # (a spare process that the code does not get to start is left out)
    r = Check.run(scenario(:idle, expect_exit: [spawned1: :killed]))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end
end
