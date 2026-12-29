# elixir heal_children.exs [ROUNDS]          (HORDE_PATH=dir: another version of Horde)
#
# Two replicas of Horde.DynamicSupervisor with fixed members and the default strategy, one
# child on the right node, a cut of 1.5 s. How many processes run the child afterwards, and
# what does terminate_child/2 say to each?
Mix.install(
  case System.get_env("HORDE_PATH") do
    nil -> [{:horde, "0.10.0"}, {:delta_crdt, "0.6.6"}]
    path -> [{:horde, path: path}]
  end
)

defmodule Nodes do
  # Two :peer nodes on 127.0.0.1, controlled over their standard io. The cookie is drawn
  # here and given to them over that. A link that is cut stays cut until heal/2.
  def start(beams) do
    cookie = String.to_atom(Base.encode16(:crypto.strong_rand_bytes(16)))
    id = Base.encode16(:crypto.strong_rand_bytes(4))
    [l, r] = for side <- ["left", "right"], do: start(~c"#{side}_#{id}", cookie, beams)
    true = on(l, Node, :connect, [name(r)])
    {l, r}
  end

  defp start(name, cookie, beams) do
    args = ~w(-kernel inet_dist_use_interface {127,0,0,1} -kernel dist_auto_connect never)c
    args = args ++ [~c"-pa" | :code.get_path()]
    options = %{name: name, host: ~c"127.0.0.1", longnames: true, args: args}
    {:ok, peer, _node} = :peer.start_link(Map.put(options, :connection, :standard_io))
    true = on(peer, :erlang, :set_cookie, [cookie])
    :ok = on(peer, :logger, :set_primary_config, [:level, :none])
    {:ok, _} = on(peer, :application, :ensure_all_started, [:horde])

    for {:module, m, beam, _} <- beams,
        do: {:module, ^m} = on(peer, :code, :load_binary, [m, ~c"script", beam])

    peer
  end

  def on(peer, mod, fun, args), do: :peer.call(peer, mod, fun, args, 60_000)
  def name(peer), do: on(peer, :erlang, :node, [])
  def cut(l, r), do: true = on(l, Node, :disconnect, [name(r)])
  def heal(l, r), do: true = on(l, Node, :connect, [name(r)])
  def stop({l, r}), do: for(p <- [l, r], do: :peer.stop(p))
end

kit =
  defmodule Kit do
    def supervisor(members) do
      {:ok, sup} =
        Horde.DynamicSupervisor.start_link(name: :sup, strategy: :one_for_one, members: members)

      Process.unlink(sup) && :ok
    end

    def spec(n), do: %{id: :worker, start: {Kit, :worker, [n]}}
    def worker(_), do: {:ok, spawn_link(fn -> Process.sleep(:infinity) end)}
    def running, do: for({_, pid, _, _} <- Horde.DynamicSupervisor.which_children(:sup), do: pid)
    def terminate(pid), do: Horde.DynamicSupervisor.terminate_child(:sup, pid)

    # a child that Horde's strategy places on `node`
    def child(node) do
      members = Map.values(:sys.get_state(:sup).members_info)

      n =
        Enum.find(1..1000, fn n ->
          spec = Supervisor.child_spec(spec(n), [])
          {:ok, %{name: {_, chosen}}} = Horde.UniformDistribution.choose_node(spec, members)
          chosen == node
        end)

      {:ok, pid} = Horde.DynamicSupervisor.start_child(:sup, spec(n))
      ^node = node(pid)
      pid
    end
  end

for round <- 1..String.to_integer(List.first(System.argv()) || "3") do
  {l, r} = nodes = Nodes.start([kit])
  members = for p <- [l, r], do: {:sup, Nodes.name(p)}
  for p <- [l, r], do: :ok = Nodes.on(p, Kit, :supervisor, [members])
  Process.sleep(1500)
  first = Nodes.on(l, Kit, :child, [Nodes.name(r)])
  Process.sleep(1000)
  [^first] = Nodes.on(l, Kit, :running, [])
  Nodes.cut(l, r)
  Process.sleep(1500)
  during = for p <- [l, r], do: length(Nodes.on(p, Kit, :running, []))
  Nodes.heal(l, r)
  Process.sleep(3000)
  now = Nodes.on(l, Kit, :running, [])
  said = for pid <- now, p <- [l, r], do: {pid == first, Nodes.on(p, Kit, :terminate, [pid])}
  Process.sleep(1000)
  left = Nodes.on(l, Kit, :running, [])

  IO.puts(
    "round #{round}: 1 child; cut: #{inspect(during)} (left, right); connected again: #{length(now)}"
  )

  IO.puts(
    "  terminate_child/2 from left, then right, {is it the first one?, answer}: #{inspect(said)}"
  )

  IO.puts("  still running: #{length(left)}, the first one among them: #{first in left}")
  Nodes.stop(nodes)
end
