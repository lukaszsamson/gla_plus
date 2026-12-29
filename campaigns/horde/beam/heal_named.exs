# elixir heal_named.exs [ROUNDS [nocut] [loaded] [auto]]          (HORDE_PATH=dir: another version of Horde)
#
# As heal_children.exs, with the child named through Horde.Registry and :ignore for a name
# that is taken, as Horde's guide has it. The registry leaves one of the copies. Does the
# supervisor know that one? Then the node where it runs stops: is it started again?
# nocut: without the cut, to compare. loaded: with all modules of Horde loaded before, as
# in a release; otherwise the VM loads a module when it is first called.
# auto: with members: :auto, otherwise the two members are named.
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
    use GenServer

    def horde(regs, sups) do
      {:ok, a} = Horde.Registry.start_link(keys: :unique, name: :reg, members: regs)

      {:ok, b} =
        Horde.DynamicSupervisor.start_link(name: :sup, strategy: :one_for_one, members: sups)

      Process.unlink(a) && Process.unlink(b) && :ok
    end

    def start_link(n) do
      case GenServer.start_link(__MODULE__, n, name: {:via, Horde.Registry, {:reg, :named}}) do
        {:ok, pid} -> {:ok, pid}
        {:error, {:already_started, _}} -> :ignore
      end
    end

    @impl true
    def init(n), do: {:ok, n}

    def spec(n), do: %{id: :worker, start: {Kit, :start_link, [n]}, restart: :transient}
    def running, do: for({_, pid, _, _} <- Horde.DynamicSupervisor.which_children(:sup), do: pid)
    def terminate(pid), do: Horde.DynamicSupervisor.terminate_child(:sup, pid)

    def tracked do
      for {_, {_, _, pid}} <- :ets.tab2list(:sys.get_state(:sup).processes_by_id), do: pid
    end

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

for round <- 1..String.to_integer(List.first(System.argv()) || "3"), side <- [:left, :right] do
  {l, r} = nodes = Nodes.start([kit])
  names = for p <- [l, r], do: Nodes.name(p)

  members = fn name ->
    if "auto" in System.argv(), do: :auto, else: for(n <- names, do: {name, n})
  end

  for p <- [l, r], do: :ok = Nodes.on(p, Kit, :horde, [members.(:reg), members.(:sup)])

  if "loaded" in System.argv() do
    for p <- [l, r] do
      {:ok, modules} = Nodes.on(p, :application, :get_key, [:horde, :modules])
      :ok = Nodes.on(p, :code, :ensure_modules_loaded, [modules])
    end
  end

  Process.sleep(1500)
  first = Nodes.on(l, Kit, :child, [Nodes.name(if side == :left, do: l, else: r)])
  Process.sleep(1000)

  if "nocut" not in System.argv() do
    Nodes.cut(l, r)
    Process.sleep(1500)
    Nodes.heal(l, r)
  end

  Process.sleep(4000)
  now = Nodes.on(l, Kit, :running, [])
  tracked = for p <- [l, r], do: Nodes.on(p, Kit, :tracked, [])

  IO.puts(
    "round #{round}, child on the #{side}: #{length(now)} running, the first one among them: #{first in now}"
  )

  IO.puts(
    "  known to the supervisors (left, right): #{inspect(for t <- tracked, do: Enum.count(now, &(&1 in t)))}"
  )

  case now do
    [pid] ->
      {gone, stays} = if node(pid) == Nodes.name(l), do: {l, r}, else: {r, l}
      :peer.stop(gone)
      Process.sleep(3000)

      IO.puts(
        "  its node stops; running on the other one: #{length(Nodes.on(stays, Kit, :running, []))}"
      )

      :peer.stop(stays)

    _ ->
      Nodes.stop(nodes)
  end
end
