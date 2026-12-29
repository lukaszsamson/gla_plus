# elixir lost_call.exs           (HORDE_PATH=dir: another version of Horde)
#
# start_child/2 for a child that belongs to the other node; the connection goes while the
# child starts. The local supervisor hears of it and marks the node dead. The caller?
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

    # the start of the child takes 3 s
    def worker(_),
      do: Process.sleep(3000) && {:ok, spawn_link(fn -> Process.sleep(:infinity) end)}

    def call(n) do
      spawn(fn ->
        spec = %{id: :worker, start: {Kit, :worker, [n]}}
        exit({:answered, Horde.DynamicSupervisor.start_child(:sup, spec)})
      end)
    end

    def watch(pid, ms) do
      ref = Process.monitor(pid)
      receive(do: ({:DOWN, ^ref, _, _, why} -> why), after: (ms -> :still_waiting))
    end

    def member(name), do: :sys.get_state(:sup).members_info[name].status

    def busy?,
      do:
        match?(
          {:current_function, {:gen, _, _}},
          Process.info(Process.whereis(:sup), :current_function)
        )
  end

{l, r} = nodes = Nodes.start([kit])
[_, right] = members = for p <- [l, r], do: {:sup, Nodes.name(p)}
for p <- [l, r], do: :ok = Nodes.on(p, Kit, :supervisor, [members])
Process.sleep(1500)

# until one is on its way to the right node (its supervisor is busy, ours is not)
find = fn find, n ->
  caller = Nodes.on(l, Kit, :call, [n])
  Process.sleep(500)

  if Nodes.on(r, Kit, :busy?, []) do
    caller
  else
    {:answered, {:ok, _}} = Nodes.on(l, Kit, :watch, [caller, 10_000])
    find.(find, n + 1)
  end
end

caller = find.(find, 1)
Nodes.cut(l, r)
Process.sleep(1000)

IO.inspect(Nodes.on(l, Kit, :member, [right]),
  label: "the other node, 1 s after the cut, for the local supervisor"
)

IO.inspect(Nodes.on(l, Kit, :watch, [caller, 20_000]), label: "the caller, 20 s later")
Nodes.heal(l, r)

IO.inspect(Nodes.on(l, Kit, :watch, [caller, 10_000]),
  label: "the caller, 10 s after the nodes are connected again"
)

Nodes.stop(nodes)
