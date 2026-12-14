# Small programs on two nodes, each in a form that keeps a law of
# GlaPlus.Laws and one that breaks it
# (test/step107_distributed_laws_test.exs).

# A set that is kept on both nodes. An addition is sent to the peer.
#
#   :union   what arrives is added (the law holds while the nodes are
#            linked; an addition that is on its way when the link goes is
#            lost for good)
#   :repair  as :union, and when the peer is back the whole set is sent
#   :last    what arrives replaces what is there
defmodule Fix.DistLaws.Replica do
  use GenServer

  def init({mode, peer}) do
    if mode == :repair, do: :ok = :net_kernel.monitor_nodes(true)
    {:ok, %{mode: mode, peer: peer, items: []}}
  end

  def handle_call({:add, item}, _from, state) do
    send(state.peer, {:items, [item]})
    {:reply, :ok, %{state | items: merge(state.items, [item])}}
  end

  def handle_info({:items, items}, %{mode: :last} = state),
    do: {:noreply, %{state | items: items}}

  def handle_info({:items, items}, state),
    do: {:noreply, %{state | items: merge(state.items, items)}}

  def handle_info({:nodeup, _node}, state) do
    send(state.peer, {:items, state.items})
    {:noreply, state}
  end

  def handle_info({:nodedown, _node}, state), do: {:noreply, state}

  defp merge(items, more), do: Enum.sort(Enum.uniq(items ++ more))
end

# A leader on each node. :least is the leader when no node it sees has a
# name before its own, and looks again when a node comes or goes;
# :stubborn is the leader.
defmodule Fix.DistLaws.Leader do
  use GenServer

  def init(mode) do
    :ok = :net_kernel.monitor_nodes(true)
    {:ok, {role(mode), mode}}
  end

  def handle_info({:nodeup, _node}, {_role, mode}), do: {:noreply, {role(mode), mode}}
  def handle_info({:nodedown, _node}, {_role, mode}), do: {:noreply, {role(mode), mode}}

  defp role(:stubborn), do: :leader

  defp role(:least) do
    me = node()
    if Enum.all?(Node.list(), &(me < &1)), do: :leader, else: :follower
  end
end

# A directory of pids on the left node, in the server's state or in a
# table of its own. :monitoring takes a pid out when its process is
# down; :forgetful keeps it.
defmodule Fix.DistLaws.Dir do
  use GenServer

  def init({where, mode}) do
    if where == :table, do: :ets.new(:dir_pids, [:named_table, :set, :private])
    {:ok, %{where: where, mode: mode, pids: []}}
  end

  def handle_call({:add, pid}, _from, state) do
    if state.mode == :monitoring, do: Process.monitor(pid)

    case state.where do
      :table ->
        :ets.insert(:dir_pids, {pid, %{since: 1}})
        {:reply, :ok, state}

      :state ->
        {:reply, :ok, %{state | pids: [pid | state.pids]}}
    end
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    case state.where do
      :table ->
        :ets.delete(:dir_pids, pid)
        {:noreply, state}

      :state ->
        {:noreply, %{state | pids: List.delete(state.pids, pid)}}
    end
  end
end

# A registry of names on each node; what one does is sent to the other.
# A name is given back by `{:unregister, name, pid}`. :careful gives back
# only the name that the pid has; :careless gives back the name.
defmodule Fix.DistLaws.Names do
  use GenServer

  def init({mode, peer}), do: {:ok, %{mode: mode, peer: peer, names: %{}}}

  def handle_call({:register, name, pid}, _from, state) do
    case state.names do
      %{^name => _other} ->
        {:reply, {:error, :taken}, state}

      names ->
        send(state.peer, {:registered, name, pid})
        {:reply, :ok, %{state | names: Map.put(names, name, pid)}}
    end
  end

  def handle_call({:unregister, name, pid}, _from, state) do
    send(state.peer, {:unregistered, name, pid})
    {:reply, :ok, %{state | names: drop(state, name, pid)}}
  end

  def handle_info({:registered, name, pid}, state),
    do: {:noreply, %{state | names: Map.put_new(state.names, name, pid)}}

  def handle_info({:unregistered, name, pid}, state),
    do: {:noreply, %{state | names: drop(state, name, pid)}}

  defp drop(%{mode: :careless, names: names}, name, _pid), do: Map.delete(names, name)

  defp drop(%{mode: :careful, names: names}, name, pid) do
    case names do
      %{^name => ^pid} -> Map.delete(names, name)
      _ -> names
    end
  end
end

defmodule Fix.DistLaws do
  @moduledoc false

  ## what the clients do

  def add(replica, item), do: GenServer.call(replica, {:add, item})

  # the link goes and nothing makes it again
  def part(peer), do: Node.disconnect(node(peer))

  # the directory is given the pid of a process of the other node, and
  # that node is stopped
  def stops(dir, bob) do
    :ok = GenServer.call(dir, {:add, bob})
    :ok = GlaPlus.Node.stop(node(bob))
  end

  # the directory is given the pid of a process of its own node that ends
  def ends(dir) do
    pid = spawn(fn -> :ok end)
    ref = Process.monitor(pid)
    receive do: ({:DOWN, ^ref, :process, ^pid, _reason} -> :ok)
    :ok = GenServer.call(dir, {:add, pid})
  end

  def idle, do: receive(do: (:never -> :ok))

  def register(names, name) do
    case GenServer.call(names, {:register, name, self()}) do
      :ok -> {:registered, name}
      other -> other
    end
  end

  # gives back a name it never had
  def unregister(names, name), do: GenServer.call(names, {:unregister, name, self()})

  ## what the laws are told to look at (GlaPlus.Laws)

  def items(view, replica), do: view.state[replica].items

  def leader?(view, name), do: match?({:leader, _mode}, view.state[name])

  # for cover_finally: the process of GlaPlus.Laws.partition_heals/3 has
  # taken the link and made it again (test/step107, step 116)
  def cut_and_healed(view), do: Map.get(view.result, :netsplit) == {:ok, :ok}

  # a predicate written wrong: the role, not whether it is :leader
  # (test/step113_law_names_test.exs)
  def role(view, name) do
    case view.state[name] do
      {role, _mode} -> role
      nil -> :starting
    end
  end

  # an instance that is not the name of a process: the function is given
  # it as the law was
  def items_of(view, {:replica, name}), do: view.state[name].items

  # the registrations that were answered :ok, as {name, process}
  def registered(view), do: claims(Map.to_list(view.result))

  defp claims([]), do: []

  defp claims([{process, {:ok, {:registered, name}}} | rest]),
    do: [{name, process} | claims(rest)]

  defp claims([_other | rest]), do: claims(rest)

  def owner(view, registry, name), do: Map.get(view.state[registry].names, name)

  # a law that is given arguments: the client's result is the value
  def answered(view, client, value), do: Map.get(view.result, client) == {:ok, value}

  # ... the pid of a process of the scenario, which the view has under its name
  def known(view, name, pid), do: Map.get(view.pids, name) == pid and view.down == []

  # ... and an observation that is
  def both(view, one, other), do: {Map.get(view.result, one), Map.get(view.result, other)}
end
