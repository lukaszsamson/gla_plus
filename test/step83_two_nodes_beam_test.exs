defmodule GlaPlus.Step83TwoNodesBeamTest do
  @moduledoc """
  The two-node scenarios of step 81 on two real nodes: the same clients
  of `Fix.Plan`, one on each of two `:peer` nodes that are connected and
  whose `:global` is in sync, a few times each. Whatever the nodes show
  has to be one of the model's outcomes.

  (The nodes are started with their output as the connection, so that
  the test's own node is no third node of the cluster.)
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag timeout: 1_800_000

  @trials 5

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_two_nodes_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    Code.put_compiler_option(:ignore_module_conflict, true)

    for file <- ["test/fixtures/plan.ex", "test/fixtures/plan_run.ex"],
        {mod, bin} <- Code.compile_file(file),
        do: File.write!(Path.join(dir, "#{mod}.beam"), bin)

    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp peers(dir) do
    paths = Enum.flat_map([dir | :code.get_path()], &[~c"-pa", to_charlist(&1)])
    id = System.unique_integer([:positive])

    for side <- [:left, :right] do
      {:ok, peer, node} =
        :peer.start(%{
          name: :"gla_#{side}#{id}",
          host: ~c"127.0.0.1",
          longnames: true,
          connection: :standard_io,
          args: paths ++ [~c"-setcookie", ~c"gla_two_nodes"]
        })

      {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
      {peer, node}
    end
  end

  # Node names as the model has them. A pid is numbered by where it first
  # appears in the result, on both sides ({:pid, 1}, {:pid, 2}, ...): which
  # pids are the same one and which differ is compared, not who they are.
  defp norm(term, names) do
    {out, _} = norm(term, names, %{})
    out
  end

  defp norm(term, names, seen) do
    case term do
      a when is_atom(a) ->
        {Map.get(names, a, a), seen}

      p when is_pid(p) ->
        number(p, seen)

      {:pid, name} when is_binary(name) ->
        number(name, seen)

      t when is_tuple(t) ->
        {l, seen} = norm(Tuple.to_list(t), names, seen)
        {List.to_tuple(l), seen}

      [h | t] ->
        {h, seen} = norm(h, names, seen)
        {t, seen} = norm(t, names, seen)
        {[h | t], seen}

      other ->
        {other, seen}
    end
  end

  defp number(pid, seen) do
    seen = Map.put_new(seen, pid, map_size(seen) + 1)
    {{:pid, seen[pid]}, seen}
  end

  defp on_nodes(dir, left, right) do
    [{pl, nl}, {pr, nr}] = started = peers(dir)
    names = %{nl => :left, nr => :right}

    try do
      true = :peer.call(pl, Node, :connect, [nr])
      :ok = :peer.call(pl, :global, :sync, [])
      :ok = :peer.call(pr, :global, :sync, [])
      a = :peer.call(pl, Fix.PlanRun, :start, [left])
      b = :peer.call(pr, Fix.PlanRun, :start, [right])
      :peer.call(pl, :erlang, :send, [a, {:go, b}])
      :peer.call(pr, :erlang, :send, [b, {:go, a}])
      await(pl, pr, names, 400)
    after
      for {peer, _} <- started do
        try do
          :peer.stop(peer)
        catch
          _, _ -> :ok
        end
      end
    end
  end

  defp await(pl, pr, names, tries) do
    results = {:peer.call(pl, Fix.PlanRun, :result, []), :peer.call(pr, Fix.PlanRun, :result, [])}

    cond do
      :none not in Tuple.to_list(results) -> norm(results, names)
      tries == 0 -> {:not_finished, norm(results, names)}
      true -> Process.sleep(50) && await(pl, pr, names, tries - 1)
    end
  end

  defp in_model(name, left, right, opts) do
    scenario = %{
      name: "two_nodes_beam_" <> name,
      files: ["test/fixtures/plan.ex"],
      nodes: [left: [:alice], right: [:bob]],
      clients: [alice: {Fix.Plan, left, [{:pid, :bob}]}, bob: {Fix.Plan, right, [{:pid, :alice}]}],
      keep_alive: [:alice, :bob],
      checks: [:one_outcome]
    }

    r = Check.run(Map.merge(scenario, Map.new(opts)))
    # (a pass, or more than one outcome: no deadlock, crash or cut-off
    # behind which the outcomes could hide)
    assert r.kind == :pass or {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    for t <- r.terminals, do: norm({t.alice, t.bob}, %{})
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
        {"name_conflict", :partition_owner, :partition_challenger, []},
        {"default_resolver", :default_owner, :default_challenger,
         [expect_exit: [spawned1: :killed], bounds: %{max_spawns: 1}]},
        {"custom_resolver", :custom_owner, :custom_challenger, [clock: :quiet]},
        {"lost_reply", :lock_disconnect_race, :lock_reply_race, []}
      ] do
    test "#{name}: what two nodes show is one of the model's outcomes", %{dir: dir} do
      outcomes =
        in_model(unquote(name), unquote(left), unquote(right), unquote(Macro.escape(opts)))

      seen = for _ <- 1..@trials, do: on_nodes(dir, unquote(left), unquote(right))
      assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
    end
  end
end
