defmodule GlaPlus.ToolFailuresTest do
  use ExUnit.Case, async: false
  alias Mix.Tasks.Gla.{Check, Coverage}
  alias GlaPlus.{Diff, Regression, Scenario}

  @moduletag :tmp_dir

  setup do
    shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(shell) end)
  end

  test "coverage treats a thrown or exiting scenario as a command error", %{tmp_dir: dir} do
    file = Path.join(dir, "bad.exs")

    for failure <- ["throw(:bad_scenario)", "exit({:shutdown, 2})"] do
      File.write!(file, failure)
      assert catch_exit(Coverage.run([file])) == {:shutdown, 3}
    end
  end

  test "reject zero workers and timeouts before launching TLC" do
    for option <- ["--workers", "--timeout"] do
      assert catch_exit(Check.run(["examples/counter/repaired.exs", option, "0"])) ==
               {:shutdown, 3}

      assert_received {:mix_shell, :error, [why]}
      assert why =~ option
    end
  end

  test "exports with the same basename generate different test modules", %{tmp_dir: dir} do
    [a, b] =
      for folder <- ["a", "b"] do
        file = Path.join([dir, folder, "race_test.exs"])
        Regression.write!(file, "bug.exs", %{kind: :counterexample, property: "Crash"})
        {:defmodule, _, [{:__aliases__, _, module}, _]} = Code.string_to_quoted!(File.read!(file))
        module
      end

    refute a == b
  end

  test "a timer budget cannot be imposed on BEAM trials" do
    s =
      Scenario.new(%{
        name: "no_tick",
        clients: [alice: {Fix.Clock, :run, []}],
        timer_budgets: %{"tb.ex:3" => 0}
      })

    assert {:incomplete, why} = Diff.prepare(s)
    assert why =~ "timer_budgets"
  end

  test "later server names are not available during sequential startup" do
    s =
      Scenario.new(%{
        name: "init_order",
        clients: [alice: {Fix.Clock, :run, []}],
        servers: [serverAA: {Fix.First, nil}, serverBB: {Fix.Second, nil}],
        registered: [:serverAA, :serverBB]
      })

    assert {:incomplete, why} = Diff.prepare(s)
    assert why =~ "registered"
  end
end
