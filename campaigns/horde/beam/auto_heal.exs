# elixir auto_heal.exs           (HORDE_PATH=dir: another version of Horde)
#
# members: :auto. A cut, and the nodes are connected again: the names of both nodes are gone
# on both, and the processes live on. Repaired on Horde's main branch (its pull request 291).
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
    def registry do
      {:ok, sup} = Horde.Registry.start_link(keys: :unique, name: :reg, members: :auto)
      Process.unlink(sup) && :ok
    end

    def owner(key) do
      me = self()

      pid =
        spawn(fn ->
          {:ok, _} = Horde.Registry.register(:reg, key, :v)
          send(me, :registered)
          Process.sleep(:infinity)
        end)

      receive(do: (:registered -> pid))
    end
  end

{l, r} = nodes = Nodes.start([kit])
for p <- [l, r], do: :ok = Nodes.on(p, Kit, :registry, [])
Process.sleep(1500)
a = Nodes.on(l, Kit, :owner, [:a])
b = Nodes.on(r, Kit, :owner, [:b])
Process.sleep(1000)

look = fn title ->
  found =
    for p <- [l, r], k <- [:a, :b], do: length(Nodes.on(p, Horde.Registry, :lookup, [:reg, k]))

  IO.inspect(found, label: "#{title}: :a and :b from left, :a and :b from right")
end

look.("connected")
Nodes.cut(l, r)
Process.sleep(1500)
look.("cut")
Nodes.heal(l, r)
Process.sleep(3000)
look.("connected again")

IO.inspect([Nodes.on(l, Process, :alive?, [a]), Nodes.on(r, Process, :alive?, [b])],
  label: "the owners are alive"
)

Nodes.stop(nodes)
