# elixir handover.exs           (HORDE_PATH=dir: another version of Horde)
#
# A process gives a name up and another process takes it. No conflict: unregister/2 has
# returned before register/3 is called. The other node hears of both in one sync, takes the
# change of owner for a name conflict and ends the process that had given the name up.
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
    def registry(members) do
      {:ok, sup} = Horde.Registry.start_link(keys: :unique, name: :reg, members: members)
      Process.unlink(sup) && :ok
    end

    # a process that calls Horde.Registry when it is told to, and nothing else
    def start, do: spawn(&loop/0)

    defp loop do
      receive do
        {from, ref, fun, args} -> send(from, {ref, apply(Horde.Registry, fun, args)})
      end

      loop()
    end

    def ask(pid, fun, args) do
      ref = Process.monitor(pid)
      send(pid, {self(), ref, fun, args})
      receive(do: ({^ref, answer} -> answer))
    end

    def watch(pid, ms) do
      ref = Process.monitor(pid)
      receive(do: ({:DOWN, ^ref, _, _, why} -> {:ended, why}), after: (ms -> :alive))
    end
  end

{l, r} = nodes = Nodes.start([kit])
members = for p <- [l, r], do: {:reg, Nodes.name(p)}
for p <- [l, r], do: :ok = Nodes.on(p, Kit, :registry, [members])
Process.sleep(1500)

for {title, pause} <- [{"taken at once", 0}, {"taken 1 s later (a sync in between)", 1000}] do
  first = Nodes.on(l, Kit, :start, [])
  second = Nodes.on(l, Kit, :start, [])
  {:ok, _} = Nodes.on(l, Kit, :ask, [first, :register, [:reg, title, :first]])
  # a name of its own that it keeps
  {:ok, _} = Nodes.on(l, Kit, :ask, [first, :register, [:reg, {title, :kept}, :first]])
  Process.sleep(1000)
  :ok = Nodes.on(l, Kit, :ask, [first, :unregister, [:reg, title]])
  Process.sleep(pause)
  {:ok, _} = Nodes.on(l, Kit, :ask, [second, :register, [:reg, title, :second]])

  IO.inspect(Nodes.on(l, Kit, :watch, [first, 2000]),
    label: "#{title}: the process that gave it up"
  )

  IO.inspect(Nodes.on(l, Horde.Registry, :lookup, [:reg, {title, :kept}]),
    label: "  its other name"
  )
end

Nodes.stop(nodes)
