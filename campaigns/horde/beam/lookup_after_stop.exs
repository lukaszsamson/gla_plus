# elixir lookup_after_stop.exs          (HORDE_PATH=dir: another version of Horde)
#
# A process on the right node has a name; that node stops. What do two lookups on the left
# say, one after the other? Then the same with all modules of Horde loaded before, as in a
# release. lookup/2 is also what a start with a :via name begins with.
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
    def horde(members) do
      {:ok, pid} = Horde.Registry.start_link(keys: :unique, name: :reg, members: members)
      Process.unlink(pid) && :ok
    end

    def owner do
      me = self()

      spawn(fn ->
        {:ok, _} = Horde.Registry.register(:reg, :k, :v)
        send(me, :ok)
        Process.sleep(:infinity)
      end)

      receive(do: (:ok -> :ok))
    end

    def look do
      Horde.Registry.lookup(:reg, :k)
    rescue
      e -> {:raised, e.__struct__, Map.get(e, :reason)}
    end
  end

for loaded <- [false, true] do
  {l, r} = Nodes.start([kit])
  members = for p <- [l, r], do: {:reg, Nodes.name(p)}
  for p <- [l, r], do: :ok = Nodes.on(p, Kit, :horde, [members])

  if loaded do
    {:ok, modules} = Nodes.on(l, :application, :get_key, [:horde, :modules])
    :ok = Nodes.on(l, :code, :ensure_modules_loaded, [modules])
  end

  Process.sleep(1000)
  :ok = Nodes.on(r, Kit, :owner, [])
  Process.sleep(1000)
  :peer.stop(r)
  Process.sleep(1000)
  looks = for _ <- 1..2, do: Nodes.on(l, Kit, :look, [])
  IO.puts("all modules loaded before: #{loaded}; lookups after the stop: #{inspect(looks)}")
  :peer.stop(l)
end
