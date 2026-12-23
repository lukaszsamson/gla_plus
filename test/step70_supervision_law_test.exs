defmodule GlaPlus.Step70SupervisionLawTest do
  @moduledoc """
  A law of a supervision tree, checked on OTP's own `supervisor`, that
  tells a right configuration from a wrong one.

  Three permanent children; the third depends on the second. One crash
  of the second. The law, an Elixir function over what an observer was
  told: when the tree has recovered, the first child is the process it
  was, the second and the third are new, and the second was initialised
  before the third. `:rest_for_one` keeps it under every schedule;
  `:one_for_one` (the third child keeps running with a dependency that
  is gone) and `:one_for_all` (the first is restarted for nothing) do
  not, and the counterexample names the law.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  defp tree(strategy, opts \\ %{}) do
    Check.run(
      Map.merge(
        %{
          name: "tree_law_#{strategy}",
          files: ["test/fixtures/tree_law.ex"],
          clients: [
            obs: {Fix.TreeLaw, :observer, []},
            c1: {Fix.TreeLaw, :run, [strategy]}
          ],
          keep_alive: [:obs, :c1],
          registered: [:obs],
          # (the second child, the third process the run starts, is killed)
          expect_exit: [spawned3: :killed],
          # (the supervisor reads the clock to count restarts)
          clock: :quiet,
          bounds: %{max_spawns: 8, max_mailbox: 6, min_int: -100, max_int: 5000},
          checks: [:permanent_children_alive, :restart_intensity, :supervisors_alive],
          finally: [{Fix.TreeLaw, :recovers_in_order}]
        },
        opts
      )
    )
  end

  test ":rest_for_one keeps the law under every schedule" do
    r = tree(:rest_for_one)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  test "a supervisor that leaves a dead permanent child registered fails the named check" do
    r =
      tree(:one_for_one, %{
        name: "tree_law_ignored_exit",
        stubs: %{{:supervisor, :restart_child, 3} => {Fix.TreeLaw, :ignore_exit}},
        finally: [],
        checks: [:permanent_children_alive]
      })

    assert r.kind == :counterexample and r.property == "permanent_children_alive", Check.format(r)
  end

  @tag :full
  test "a supervisor that survives excessive restarts fails the intensity check" do
    r =
      tree(:one_for_one, %{
        name: "tree_law_excess_restarts",
        stubs: %{{:supervisor, :add_restart, 1} => {Fix.TreeLaw, :too_many_restarts}},
        finally: [],
        checks: [:restart_intensity]
      })

    assert r.kind == :counterexample and r.property == "restart_intensity", Check.format(r)
  end

  for strategy <- [:one_for_one, :one_for_all] do
    @tag :full
    test "#{strategy} does not: a counterexample that names the law" do
      r = tree(unquote(strategy))
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.TreeLaw.recovers_in_order/1"
      assert Enum.any?(r.trace, &(&1.loc =~ "supervisor.erl"))
    end
  end
end
