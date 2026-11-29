defmodule GlaPlus.Step67TaskIgnoreTest do
  @moduledoc """
  A bug of Elixir's own `Task`, found from the scenario alone.

  `Task.ignore/1` looked for the reply with `after 0` and then took the
  monitor away. A reply that arrived between the two stayed in the
  caller's mailbox, and `ignore/1` returned `nil` (elixir-lang/elixir
  #16064; fixed on main by 4104cd687, which flushes the reply). `Task`
  is translated from the source of the Elixir that runs the test, so
  the model has the bug exactly where that Elixir has it: with the fix
  no run leaves a message behind, without it one does.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  # Does this Elixir's Task.ignore/1 flush the reply? Read from the
  # compiled module (a released Elixir has no source on this machine):
  # the fix is a call of the private flush_reply/1 in ignore/1 (or
  # in the function it was moved to).
  defp fixed? do
    {:ok, core} = GlaPlus.Loader.core(Task)

    core
    |> :cerl.module_defs()
    |> Enum.filter(fn {name, _} ->
      String.starts_with?(to_string(:cerl.fname_id(name)), "ignore")
    end)
    |> Enum.any?(fn {_, def} ->
      :cerl_trees.fold(
        fn node, found ->
          found or
            (:cerl.type(node) == :apply and :cerl.type(:cerl.apply_op(node)) == :var and
               :cerl.var_name(:cerl.apply_op(node)) == {:flush_reply, 1})
        end,
        false,
        def
      )
    end)
  end

  test "Task.ignore/1: a reply is left in the mailbox exactly where this Elixir's source leaves it" do
    r =
      Check.run(%{
        name: "task_ignore",
        files: ["test/fixtures/task_ignore.ex"],
        clients: [c1: {Fix.TaskIgnore, :run, []}],
        keep_alive: [:c1],
        clock: :quiet,
        bounds: %{max_int: 10_000},
        checks: [:one_outcome]
      })

    # (the task has answered or it has not: more than one outcome either way)
    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
    outcomes = for %{c1: {:ok, outcome}} <- r.terminals, do: outcome

    assert {{:ok, :done}, :clean} in outcomes
    assert {nil, :clean} in outcomes
    stray = for {nil, {:stray, {_ref, :done}}} = o <- outcomes, do: o

    if fixed?() do
      assert stray == [],
             "this Elixir flushes the reply, the model leaves one: #{inspect(outcomes)}"

      assert length(outcomes) == 2
    else
      assert length(stray) == 1,
             "this Elixir leaves the reply, the model does not: #{inspect(outcomes)}"

      assert length(outcomes) == 3
    end
  end

  test "with the check by name: the run that leaves the reply, or a pass" do
    r =
      Check.run(%{
        name: "task_ignore_stray",
        files: ["test/fixtures/task_ignore.ex"],
        clients: [c1: {Fix.TaskIgnore, :run_only, []}],
        keep_alive: [:c1],
        clock: :quiet,
        bounds: %{max_int: 10_000},
        checks: [:no_stray_messages]
      })

    if fixed?() do
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    else
      assert r.kind == :counterexample and r.property == "no_stray_messages", Check.format(r)
      assert Enum.any?(r.trace, &(&1.loc =~ "lib/task.ex"))
    end
  end
end
