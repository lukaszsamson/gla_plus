# elixir warm.exs
#
# The scenarios begin with two replicas that are in sync (HC.WarmCrdt, HC.WarmReg, HC.WarmSup).
# This compares their states with those of a Horde.Registry and a Horde.DynamicSupervisor
# that were started on two real nodes and have been up for two seconds. Printed: every field
# that differs. Not compared: references, ids and time stamps, and how often a node has
# written (dots); of the CRDT's map, the values are.
Mix.install([{:horde, "0.10.0"}, {:delta_crdt, "0.6.6"}])

defmodule Nodes do
  def start(names) do
    cookie = String.to_atom(Base.encode16(:crypto.strong_rand_bytes(16)))
    peers = [l, _] = for n <- names, do: start(n, cookie)
    true = on(l, Node, :connect, [List.last(names)])
    peers
  end

  defp start(node, cookie) do
    [name, _] = String.split(to_string(node), "@")
    args = ~w(-kernel inet_dist_use_interface {127,0,0,1} -kernel dist_auto_connect never)c
    args = args ++ [~c"-pa" | :code.get_path()]
    options = %{name: String.to_charlist(name), host: ~c"127.0.0.1", longnames: true, args: args}
    {:ok, peer, ^node} = :peer.start_link(Map.put(options, :connection, :standard_io))
    true = on(peer, :erlang, :set_cookie, [cookie])
    {:ok, _} = on(peer, :application, :ensure_all_started, [:horde])
    :ok = on(peer, :logger, :set_primary_config, [:level, :none])
    peer
  end

  def on(peer, mod, fun, args), do: :peer.call(peer, mod, fun, args, 60_000)
end

names = fn ->
  id = Base.encode16(:crypto.strong_rand_bytes(4))
  for side <- ["left", "right"], do: :"#{side}_#{id}@127.0.0.1"
end

# the source of the campaign, with the names of the real nodes for :left and :right
load = fn peers, [left, right] ->
  source =
    for file <- ["registry.ex", "supervisor.ex"], into: "" do
      File.read!(Path.join([__DIR__, "..", file])) <> "\n"
    end

  source = Regex.replace(~r/:left\b/, source, inspect(left))
  source = Regex.replace(~r/:right\b/, source, inspect(right))
  Code.put_compiler_option(:ignore_module_conflict, true)

  for {m, beam} <- Code.compile_string(source),
      p <- peers,
      do: {:module, ^m} = Nodes.on(p, :code, :load_binary, [m, ~c"campaign", beam])
end

defmodule Seen do
  def plain(term, sides) do
    case term do
      r when is_reference(r) -> :ref
      p when is_pid(p) -> :pid
      a when is_map_key(sides, a) -> sides[a]
      %MapSet{} -> {:set, term |> Enum.map(&plain(&1, sides)) |> Enum.sort()}
      %{__struct__: s} -> {s, plain(Map.from_struct(term), sides)}
      %{} -> Map.new(term, fn {k, v} -> {plain(k, sides), plain(v, sides)} end)
      [h | t] -> [plain(h, sides) | plain(t, sides)]
      t when is_tuple(t) -> t |> Tuple.to_list() |> plain(sides) |> List.to_tuple()
      other -> other
    end
  end

  def crdt(state) do
    values = Map.new(state.crdt_state.value, fn {k, v} -> {k, for({{x, _}, _} <- v, do: x)} end)

    state
    |> Map.from_struct()
    |> Map.drop([:node_id, :merkle_map])
    |> Map.put(:crdt_state, values)
  end

  def fields(peer, sides) do
    state = fn name -> Nodes.on(peer, :sys, :get_state, [name]) end
    table = fn t -> Nodes.on(peer, :ets, :tab2list, [t]) |> Enum.sort() end

    %{
      "reg.Crdt": crdt(state.(:"reg.Crdt")),
      reg: Map.from_struct(state.(:reg)),
      members_reg: %{rows: table.(:members_reg)},
      keys_reg: %{rows: table.(:keys_reg)},
      "sup.Crdt": crdt(state.(:"sup.Crdt")),
      # (the map from references to names is turned into the list of names)
      sup:
        Map.from_struct(state.(:sup))
        |> Map.update!(:supervisor_ref_to_name, &Enum.sort(Map.values(&1)))
    }
    |> Map.new(fn {k, fields} -> {k, plain(fields, sides)} end)
  end
end

collect = fn start ->
  [left, right] = ns = names.()
  peers = Nodes.start(ns)
  start.(peers, ns)
  Process.sleep(2000)
  fields = for p <- peers, do: Seen.fields(p, %{left => :left, right => :right})
  for p <- peers, do: :peer.stop(p)
  fields
end

real =
  collect.(fn peers, ns ->
    load.(peers, ns)

    for p <- peers do
      # the starter must live on, and the replica is linked to it
      Nodes.on(p, Code, :eval_string, [
        """
        me = self()
        spawn(fn ->
          {:ok, _} = Horde.Registry.start_link(keys: :unique, name: :reg, members: for(n <- ns, do: {:reg, n}))
          {:ok, _} = Horde.DynamicSupervisor.start_link(name: :sup, strategy: :one_for_one, distribution_strategy: HC.Place, members: for(n <- ns, do: {:sup, n}))
          send(me, :up)
          Process.sleep(:infinity)
        end)
        receive do: (:up -> :ok)
        """,
        [ns: ns]
      ])
    end
  end)

warm =
  collect.(fn peers, ns ->
    load.(peers, ns)

    for p <- peers do
      Nodes.on(p, Code, :eval_string, [
        """
        me = self()
        spawn(fn ->
          HC.Reg.warm()
          HC.Sup.warm()
          send(me, :up)
          Process.sleep(:infinity)
        end)
        receive do: (:up -> :ok)
        """
      ])
    end

    for p <- peers, do: Nodes.on(p, HC.Sup, :join, [])
    for p <- peers, _ <- 1..2, do: Nodes.on(p, HC.Reg, :sync, [])
  end)

for {side, r, w} <- Enum.zip([[:left, :right], real, warm]), {server, fields} <- r do
  other = w[server]
  keys = Enum.uniq(Map.keys(fields) ++ Map.keys(other))
  differ = for k <- keys, fields[k] != other[k], do: k
  IO.puts("#{side} #{server}: #{length(keys)} fields, #{length(differ)} differ")

  for k <- differ,
      do: IO.puts("  #{k}\n    real: #{inspect(fields[k])}\n    warm: #{inspect(other[k])}")
end
