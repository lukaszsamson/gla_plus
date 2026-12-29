# elixir update_in_conflict.exs [ROUNDS]          (HORDE_PATH=dir: another version of Horde)
#
# A name conflict whose winner loses the name. After a cut a process on the left and one on
# the right have the same name. The one that is to lose calls update_value/3 when its
# registry has the conflict in its mailbox: the registry ends it, then takes its update and
# writes the dead process back as the owner, over the winner; and then removes the name,
# because its owner is dead. The winner lives on without it.
# calm: no update; it shows which side loses (the clock that decides is the monotonic time
#   of each VM, so it is always the same side)
# forced: the order is made with :sys.suspend/1 of the loser's registry
# free: nothing is held, and the owner on the losing side updates all the time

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

    def owner(key, how) do
      me = self()

      pid =
        spawn(fn ->
          {:ok, _} = Horde.Registry.register(:reg, key, 0)
          send(me, :registered)

          case how do
            :calm -> :ok
            :forced -> receive(do: (:update -> update(key)))
            :free -> updates(key)
          end

          Process.sleep(:infinity)
        end)

      receive(do: (:registered -> pid))
    end

    def update(key), do: Horde.Registry.update_value(:reg, key, &(&1 + 1))

    defp updates(key) do
      update(key)
      updates(key)
    end
  end

{l, r} = nodes = Nodes.start([kit])
members = for p <- [l, r], do: {:reg, Nodes.name(p)}
for p <- [l, r], do: :ok = Nodes.on(p, Kit, :registry, [members])
Process.sleep(1500)

round = fn key, how, loser ->
  Nodes.cut(l, r)
  Process.sleep(200)

  [a, b] =
    owners =
    for p <- [l, r], do: {p, Nodes.on(p, Kit, :owner, [key, (p == loser && how) || :calm])}

  Process.sleep(200)
  if how == :forced, do: Nodes.on(loser, :sys, :suspend, [:reg])
  Nodes.heal(l, r)

  if how == :forced do
    Process.sleep(1000)
    {_, pid} = List.keyfind(owners, loser, 0)
    Nodes.on(loser, :erlang, :send, [pid, :update])
    Process.sleep(300)
    Nodes.on(loser, :sys, :resume, [:reg])
  end

  Process.sleep(1500)
  alive = for {p, pid} <- [a, b], do: Nodes.on(p, Process, :alive?, [pid])
  found = for p <- [l, r], do: length(Nodes.on(p, Horde.Registry, :lookup, [:reg, key]))
  for {p, pid} <- owners, do: Nodes.on(p, Process, :exit, [pid, :kill])
  %{alive: alive, found: found}
end

rounds = String.to_integer(List.first(System.argv()) || "10")
IO.puts("alive: the two owners (left, right); found: entries seen from left and right")
calm = round.(:calm, :calm, nil)
IO.inspect(calm, label: "calm")
loser = if calm.alive == [true, false], do: r, else: l

for how <- [:forced, :free] do
  seen = for i <- 1..rounds//1, do: round.({how, i}, how, loser)
  IO.inspect(Enum.frequencies(seen), label: "#{how}, #{rounds} rounds")
end

Nodes.stop(nodes)
