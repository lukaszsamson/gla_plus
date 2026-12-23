defmodule GlaPlus.Step67TaskFixesTest do
  @moduledoc """
  Bugs of Elixir's own `Task`, found from a scenario with no property.

  Elixir's main branch got a series of fixes to `Task` in November
  2026. `Task` is translated from the source of the Elixir that runs
  the test, so the model has each bug exactly where that Elixir has it.
  For each of three: a client of a few lines and `checks:
  [:one_outcome]`; the outcomes include the wrong one on an Elixir
  without the fix and do not on one with it. Which this Elixir is, is
  read from the compiled `Task` (a released Elixir has no source on the
  machine).

    * #16064 (4104cd687): `Task.ignore/1` leaves the reply behind.
    * #16114 (11b986a33): `Task.await/2` that times out leaves the
      reply behind. Found only since a receive's timeout is a step of
      its own (step 40): the reply arrives after the receive has given
      up and before the demonitor.
    * #16115 (25db16c0a): `Task.shutdown/1` says `:noproc` for a task
      that ended with a reason, when the `DOWN` is still on its way.
      Needs `async_signals: true` (step 40).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  # Does a function of Task whose name begins with `prefix` contain a
  # node that `wanted` accepts?
  defp in_task?(prefix, wanted) do
    {:ok, core} = GlaPlus.Loader.core(Task)

    core
    |> :cerl.module_defs()
    |> Enum.filter(fn {name, _} ->
      String.starts_with?(to_string(:cerl.fname_id(name)), prefix)
    end)
    |> Enum.any?(fn {_, def} ->
      :cerl_trees.fold(fn node, found -> found or wanted.(node) end, false, def)
    end)
  end

  defp calls_local?(node, fa),
    do:
      :cerl.type(node) == :apply and :cerl.type(:cerl.apply_op(node)) == :var and
        :cerl.var_name(:cerl.apply_op(node)) == fa

  # (the fix asks, with the message {Task, ref} sent through the task's
  # alias, whether the monitor is still there)
  defp task_probe?(node) do
    :cerl.type(node) == :tuple and length(:cerl.tuple_es(node)) == 2 and
      :cerl.is_literal(hd(:cerl.tuple_es(node))) and
      :cerl.concrete(hd(:cerl.tuple_es(node))) == Task
  end

  defp outcomes(fun, opts \\ []) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "task_#{fun}",
            files: ["test/fixtures/task_fixes.ex"],
            clients: [c1: {Fix.TaskFixes, fun, []}],
            keep_alive: [:c1],
            clock: :quiet,
            bounds: %{max_int: 10_000},
            checks: [:one_outcome]
          },
          Map.new(opts)
        )
      )

    # (the task has answered in time or it has not: two outcomes at least)
    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
    for %{c1: {:ok, outcome}} <- r.terminals, do: outcome
  end

  @tag :full
  test "Task.ignore/1 (#16064): the reply is left where this Elixir's source leaves it" do
    outcomes = outcomes(:ignore)
    assert {{:ok, :done}, :clean} in outcomes
    assert {nil, :clean} in outcomes
    stray = for {nil, {:stray, {_ref, :done}}} = o <- outcomes, do: o

    if in_task?("ignore", &calls_local?(&1, {:flush_reply, 1})) do
      assert stray == [] and length(outcomes) == 2, inspect(outcomes)
    else
      assert length(stray) == 1 and length(outcomes) == 3, inspect(outcomes)
    end
  end

  test "Task.ignore/1 with the check by name: the run that leaves the reply, or a pass" do
    r =
      Check.run(%{
        name: "task_ignore_stray",
        files: ["test/fixtures/task_fixes.ex"],
        clients: [c1: {Fix.TaskFixes, :ignore_only, []}],
        keep_alive: [:c1],
        clock: :quiet,
        bounds: %{max_int: 10_000},
        checks: [:no_stray_messages]
      })

    if in_task?("ignore", &calls_local?(&1, {:flush_reply, 1})) do
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    else
      assert r.kind == :counterexample and r.property == "no_stray_messages", Check.format(r)
      assert Enum.any?(r.trace, &(&1.loc =~ "lib/task.ex"))
    end
  end

  @tag :full
  test "Task.await/2 that times out (#16114): the reply is left where this Elixir leaves it" do
    outcomes = outcomes(:await)
    assert {:done, :clean} in outcomes
    assert {:timeout, :clean} in outcomes
    stray = for {:timeout, {:stray, {_ref, :done}}} = o <- outcomes, do: o

    if in_task?("await_receive", &calls_local?(&1, {:flush_reply, 1})) do
      assert stray == [] and length(outcomes) == 2, inspect(outcomes)
    else
      assert length(stray) == 1 and length(outcomes) == 3, inspect(outcomes)
    end
  end

  # (the fix: cancel_timer/1 says whether the timer has fired, and then
  # its message is waited for; await_many has the timer as an argument)
  defp awaits_timer? do
    {:ok, core} = GlaPlus.Loader.core(Task)

    Enum.any?(:cerl.module_defs(core), fn {name, _} ->
      {:cerl.fname_id(name), :cerl.fname_arity(name)} == {:await_many, 6}
    end)
  end

  @tag :full
  test "Task.await_many/2 and a timer that has fired (#16020): its message is left where this Elixir leaves it" do
    # (no clock: the timer may fire at any moment; async_signals: it has
    # fired before its message is there)
    outcomes = outcomes(:await_many, async_signals: true, clock: false)
    assert {[:done], :clean} in outcomes
    assert {:timeout, :clean} in outcomes
    stray = for {[:done], {:stray, {:ref, _, _}}} = o <- outcomes, do: o

    if awaits_timer?() do
      assert stray == [], inspect(outcomes)
    else
      assert length(stray) == 1, inspect(outcomes)
    end

    # without async_signals a timer that has fired has delivered: the
    # window is not there on either Elixir
    quiet = outcomes(:await_many, clock: false)
    assert [] == for({[:done], {:stray, _}} = o <- quiet, do: o)
  end

  @tag :full
  test "Task.shutdown/1 while the DOWN is on its way (#16115): :noproc where this Elixir says it" do
    outcomes = outcomes(:shutdown, async_signals: true, allow_crash: true)
    assert {:exit, :boom} in outcomes

    if in_task?("flush_noproc", &task_probe?/1) do
      assert {:exit, :noproc} not in outcomes, inspect(outcomes)
    else
      assert {:exit, :noproc} in outcomes, inspect(outcomes)
    end

    # without async_signals a death and its messages are one moment, and
    # the window is not there on either Elixir
    assert {:exit, :noproc} not in outcomes(:shutdown, allow_crash: true)
  end

  for {fun, child, marker} <- [
        {:stream_exit, :spawned2, {:spawn_link_monitor, 2}},
        {:supervised_stream_exit, :spawned3, {:stream_monitor_spawned, 6}}
      ] do
    if fun not in [:stream_exit], do: @tag(:full)

    test "#{fun} preserves the exit reason where Elixir's stream monitors in time" do
      fun = unquote(fun)

      r =
        Check.run(%{
          name: "source_#{fun}",
          files: ["test/fixtures/task_fixes.ex"],
          clients: [c1: {Fix.TaskFixes, fun, []}],
          keep_alive: [:c1],
          task_stream: :source,
          async_signals: true,
          expect_exit: [{unquote(child), :boom}],
          clock: :quiet,
          bounds: %{max_int: 10000, max_spawns: 4},
          checks: [:one_outcome]
        })

      {:ok, core} = GlaPlus.Loader.core(Task.Supervised)

      fixed? =
        Enum.any?(:cerl.module_defs(core), fn {name, _} ->
          :cerl.var_name(name) == unquote(Macro.escape(marker))
        end)

      if fixed? do
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert r.terminals == [%{c1: {:ok, [exit: :boom]}}]
      else
        assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

        assert Enum.sort(r.terminals) == [
                 %{c1: {:ok, [exit: :boom]}},
                 %{c1: {:ok, [exit: :noproc]}}
               ]
      end
    end
  end
end
