defmodule GlaPlus.Step83TwoNodesBeamTest do
  @moduledoc """
  The two-node scenarios of step 81 on two real nodes: the same clients
  of `Fix.Plan`, one on each of two `:peer` nodes that are connected and
  whose `:global` is in sync, a few times each. Whatever the nodes show
  has to be one of the model's outcomes.

  A pid in a result is numbered by where it first appears, on both
  sides: which pids are the same one is compared, not who they are.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelCase, RealRuns, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000

  @trials 5
  # the name conflicts, which the model does not always finish
  @conflicts %{
    "name_conflict" => {:partition_owner, :partition_challenger, []},
    "default_resolver" =>
      {:default_owner, :default_challenger,
       [expect_exit: [spawned1: :killed], bounds: %{max_spawns: 1}]},
    "custom_resolver" => {:custom_owner, :custom_challenger, [clock: :quiet]}
  }

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_two_nodes_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, ["test/fixtures/plan.ex"])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp in_model(name, left, right, opts) do
    scenario = %{
      name: "two_nodes_beam_" <> name,
      files: ["test/fixtures/plan.ex"],
      nodes: [left: [:alice], right: [:bob]],
      clients: [alice: {Fix.Plan, left, [{:pid, :bob}]}, bob: {Fix.Plan, right, [{:pid, :alice}]}],
      keep_alive: [:alice, :bob],
      observe: {GlaPlus.ModelCase, :results}
    }

    r = Check.run(Map.merge(scenario, Map.new(opts)))
    # (in the three scenarios with a name conflict the challenger's
    # registration can replace the name on the owner's node, and no
    # conflict comes: "late", below. The ends are those of the runs that
    # finish.)
    verdict =
      if is_map_key(@conflicts, name),
        do: r.kind == :counterexample and r.property == "Deadlock",
        else: r.kind == :pass and r.exhaustive

    assert verdict, Check.format(r)
    assert is_list(r.terminals), Check.format(r)

    for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})
  end

  for {name, left, right, opts} <- [
        {"monitor", :node_client, :node_worker, [clock: :quiet]},
        {"pg", :pg_publisher, :pg_reader, []},
        {"pg_reconnect", :pg_anchor, :pg_reconnect, []},
        {"lock_retry", :timed_lock_owner, :retry_lock, [clock: :quiet, bounds: %{max_int: 250}]},
        {"lock_wait", :timed_lock_owner, :wait_for_lock, []},
        {"lock_compete", :race_lock, :race_lock, []},
        {"lock_disconnect", :lock_on_peer, :lock_after_disconnect, []},
        {"lock_refused", :lock_owner, :lock_client, []},
        {"lock_reconnect", :lock_owner, :reconnect_lock, []},
        {"names", :global_owner, :global_client, []},
        {"lost_reply", :lock_disconnect_race, :lock_reply_race, []}
        | for({name, {left, right, opts}} <- @conflicts, do: {name, left, right, opts})
      ] do
    if name not in ["lock_refused"], do: @tag(:full)

    test "#{name}: what two nodes show is one of the model's outcomes", %{dir: dir} do
      outcomes =
        in_model(unquote(name), unquote(left), unquote(right), unquote(Macro.escape(opts)))

      seen =
        ModelCase.peer_trials(@trials, fn ->
          RealRuns.two(dir, Fix.Plan, unquote(left), unquote(right), where: true)
        end)

      seen =
        if is_map_key(@conflicts, unquote(name)), do: Enum.reject(seen, &stuck?/1), else: seen

      assert seen != [], "none of #{@trials} runs finished"
      RealRuns.among(seen, outcomes)
    end
  end

  # (the deadlock of the model, which in_model/4 has asserted: both wait in
  # their receive, the challenger for the conflict)
  defp stuck?(run) do
    match?(
      {:not_finished, {:none, :none},
       %{left: [{Fix.Plan, :partition_owner, 2, _} | _], right: [{Fix.Plan, fun, 1, _} | _]}}
      when fun in [:partition_challenger, :default_challenger, :custom_challenger],
      run
    )
  end

  # The deadlock that the model has for the three name conflicts (here
  # and in test/step81_plan_test.exs), on real nodes: the challenger's
  # name server hears of the nodedown late (Fix.Plan.late/3). The
  # registration goes to the owner's node, both nodes have the
  # challenger under the name, and nobody is told of a conflict. A run
  # in which the nodedown was in time ends as usual.
  for {owner, challenger, usual, let_go} <- [
        {:partition_owner, :late_partition_challenger, "name_conflict", {:yes, false}},
        {:default_owner, :late_default_challenger, "default_resolver", {:yes, false}},
        {:custom_owner, :late_custom_challenger, "custom_resolver", {:yes, true}}
      ] do
    if owner != :partition_owner, do: @tag(:full)

    test "#{challenger}: a registration can replace the name without a conflict", %{dir: dir} do
      stuck = {{:ok, :ok}, {:ok, {:stuck, unquote(let_go)}}}
      in_time = {{:ok, :ok}, {:ok, {:finished, {:yes, true}}}}
      opts = [where: true, limit_ms: 60_000]
      run = fn -> RealRuns.two(dir, Fix.Plan, unquote(owner), unquote(challenger), opts) end
      seen = RealRuns.shows(run, stuck, fn _ -> true end)

      # (any other run ends as one of the model without the late nodedown)
      for other <- Enum.uniq(seen) -- [stuck, in_time] do
        assert {alice, {:ok, {:finished, bob}}} = other
        {left, right, more} = @conflicts[unquote(usual)]
        assert {alice, {:ok, bob}} in in_model(unquote(usual), left, right, more)
      end
    end
  end
end
