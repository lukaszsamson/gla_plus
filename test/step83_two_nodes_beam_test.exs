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
    :ok = TwoNodes.compile(dir, ["test/fixtures/plan.ex", "test/fixtures/late_nodedown.ex"])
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

    {r, for(t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob}))}
  end

  # The function and the line of the receive in which each process waits, in
  # the deadlock of the model and on two real nodes. (The line is that of the
  # expression before the receive, in a trace and on the BEAM.)
  defp model_wait(r) do
    for proc <- ["alice", "bob"] do
      own = for %{proc: ^proc, loc: loc} = step when loc != "" <- r.trace, do: step
      assert List.last(own).text == "waits in receive", Check.format(r)
      lines = for %{loc: "test/fixtures/plan.ex:" <> line} <- own, do: String.to_integer(line)
      List.last(lines)
    end
  end

  defp real_wait({:not_finished, {:none, :none}, %{left: left, right: right}}) do
    for frames <- [left, right] do
      with [{Fix.Plan, _, _, line} | _] <- frames, do: line
    end
  end

  defp real_wait(_), do: nil

  for {name, left, right, opts} <- [
        {"monitor", :node_client, :node_worker, [clock: :quiet]},
        # (OTP 27 and 28: the publisher leaves while the scopes meet, and the
        # reader's ends; docs/STEP41.md, step 220)
        {"pg", :pg_publisher, :pg_reader, [allow_crash: true]},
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
      {r, outcomes} =
        in_model(unquote(name), unquote(left), unquote(right), unquote(Macro.escape(opts)))

      seen =
        ModelCase.peer_trials(@trials, fn ->
          RealRuns.two(dir, Fix.Plan, unquote(left), unquote(right), where: true)
        end)

      # (the deadlock of the model, which in_model/4 has asserted: both wait in
      # their receive, the challenger for the conflict, at the same lines)
      wait = if is_map_key(@conflicts, unquote(name)), do: model_wait(r)
      {stuck, seen} = Enum.split_with(seen, &(wait != nil and real_wait(&1) == wait))

      if stuck != [],
        do: RealRuns.note("#{unquote(name)}: #{length(stuck)} of #{@trials} runs wait for ever")

      assert seen != [], "none of #{@trials} runs finished"
      RealRuns.among(seen, outcomes)
    end
  end

  # The deadlock that the model has for the three name conflicts (here
  # and in test/step81_plan_test.exs), on real nodes: the challenger's
  # name server hears of the nodedown late (Fix.LateNodedown holds it back
  # until the registrar has asked for the nodes, and says if it did not get
  # to that). The registration goes to the owner's node, both nodes have the
  # challenger under the name, and nobody is told of a conflict. The
  # conflict can come all the same: such a run ends as usual.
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
      held = fn -> RealRuns.two(dir, Fix.Plan, unquote(owner), unquote(challenger), opts) end
      run = fn -> RealRuns.counted(held, "a nodedown after the registrar's question", 3) end
      # (a run that does not finish, after a minute, is none of the model's:
      # the helper lets go of one that waits for the conflict)
      seen = RealRuns.shows(run, stuck, &(not match?({:not_finished, _, _}, &1)), 10)

      # (any other run ends as one of the model without the late nodedown)
      for other <- Enum.uniq(seen) -- [stuck, in_time] do
        assert {alice, {:ok, {:finished, bob}}} = other
        {left, right, more} = @conflicts[unquote(usual)]
        {_, outcomes} = in_model(unquote(usual), left, right, more)
        assert {alice, {:ok, bob}} in outcomes
      end
    end
  end
end
