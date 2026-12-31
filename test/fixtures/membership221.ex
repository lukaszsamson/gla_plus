defmodule Fix.Membership221 do
  @moduledoc false
  # What a watcher is told of a membership (step 221). The view's functions, the
  # members, and the two sides of the run on real nodes.
  alias Fix.Membership221.{Registry, Watcher}

  # ---- the view

  # What a watcher wrote down: the newest first, a snapshot last.
  def news(view, watcher) do
    case view.state[watcher] do
      %{told: [_ | _] = told} ->
        [{:snapshot, first} | rest] = :lists.reverse(told)
        {first, rest}

      _ ->
        nil
    end
  end

  def members(view, _watcher) do
    case view.state.registry do
      %{members: members} -> members
      nil -> nil
    end
  end

  # (for :pg: what the only process that joins and leaves has read at the end)
  def read(view, _watcher) do
    case view.result.bob do
      {:ok, {:members, all}} -> all
      _ -> nil
    end
  end

  # ---- members

  def join(registry), do: GenServer.call(registry, {:join, self()})

  def join_leave(registry) do
    :ok = GenServer.call(registry, {:join, self()})
    GenServer.call(registry, {:leave, self()})
  end

  # the link goes and comes back
  def cut(node) do
    Node.disconnect(node)
    Node.connect(node)
  end

  # ---- :pg on one node

  def pg_changes(alice, other) do
    :ready = GenServer.call(alice, :ready)
    :ok = :pg.join(:scope221, :red, self())
    :ok = :pg.join(:scope221, :red, other)
    :ok = :pg.leave(:scope221, :red, self())
    :ok = :pg.join(:scope221, :red, self())
    {:members, :pg.get_members(:scope221, :red)}
  end

  def pg_watch(alice), do: GenServer.cast(alice, :watch)

  # ---- two real nodes: the registry is on the left, the watcher on the right.
  # Every step waits for a message or for a state, none for a time.

  # The watcher's node goes, somebody joins, the node comes back.
  def left_late(_) do
    {registry, right} = subscribed()
    away(right)
    dropped(registry)
    :ok = GenServer.call(registry, {:join, :late})
    true = Node.connect(node(right))
    send(right, :back)
    ended(registry)
  end

  # Somebody joins, and the registry gets to it when the node has gone and is
  # back: it has not heard of that yet, and tells the watcher.
  def left_busy(_) do
    {registry, right} = subscribed()
    :ok = :sys.suspend(registry)
    bob = Task.async(fn -> GenServer.call(registry, {:join, :late}) end)
    queued(registry, 1)
    away(right)
    queued(registry, 2)
    true = Node.connect(node(right))
    :ok = :sys.resume(registry)
    :ok = Task.await(bob, :infinity)
    # (what the registry sent is ahead of this only if it is of one process)
    send(right, :back)
    ended(registry)
  end

  defp subscribed do
    {:ok, registry} = GenServer.start(Registry, :ok)
    right = receive(do: ({:where, from} -> from))
    send(right, {:registry, registry})
    receive do: (:subscribed -> {registry, right})
  end

  defp away(right) do
    ref = Process.monitor(right)
    send(right, :cut)
    receive do: ({:DOWN, ^ref, _, _, :noconnection} -> :ok)
  end

  defp ended(registry) do
    has = receive(do: ({:has, has} -> has))
    {has, :sys.get_state(registry).members}
  end

  defp dropped(registry) do
    if map_size(:sys.get_state(registry).watchers) > 0, do: dropped(registry), else: :ok
  end

  def queued(pid, n) do
    case Process.info(pid, :message_queue_len) do
      {:message_queue_len, ^n} -> :ok
      _ -> queued(pid, n)
    end
  end

  def right_none(left), do: right(left, :none, 0)
  def right_again(left), do: right(left, :again, 0)
  def right_full(left), do: right(left, :full, 0)
  # (with news on its way: nodedown, nodeup and the news are in the mailbox of
  # the watcher before it goes on)
  def right_again_busy(left), do: right(left, :again, 3)
  def right_full_busy(left), do: right(left, :full, 3)

  defp right(left, how, news) do
    send(left, {:where, self()})
    registry = receive(do: ({:registry, pid} -> pid))
    {:ok, watcher} = GenServer.start(Watcher, {how, registry})
    [{:snapshot, []}] = :sys.get_state(watcher).told
    :ok = :sys.suspend(watcher)
    send(left, :subscribed)
    receive do: (:cut -> :ok)
    monitored(left)
    true = Node.disconnect(node(left))
    receive do: (:back -> :ok)
    if news > 0, do: queued(watcher, news)
    :ok = :sys.resume(watcher)
    # (nodeup was in its mailbox before :back could come)
    told = :sys.get_state(watcher).told
    send(left, {:has, told})
    told
  end

  defp monitored(pid) do
    {:monitored_by, by} = Process.info(self(), :monitored_by)
    if pid in by, do: :ok, else: monitored(pid)
  end
end

defmodule Fix.Membership221.Registry do
  @moduledoc false
  # Who is in, and who is told of it.
  use GenServer

  def init(_), do: {:ok, %{members: [], watchers: %{}}}

  def handle_call(:members, _from, s), do: {:reply, s.members, s}

  # (`tag` comes back in every message of this subscription)
  def handle_call({:watch, tag}, {pid, _}, s), do: {:reply, :ok, watch(pid, tag, s)}

  # in one step
  def handle_call({:watch_members, tag}, {pid, _}, s),
    do: {:reply, s.members, watch(pid, tag, s)}

  def handle_call({:join, member}, _from, s) do
    tell(s, {:join, [member]})
    {:reply, :ok, %{s | members: s.members ++ [member]}}
  end

  def handle_call({:leave, member}, _from, s) do
    tell(s, {:leave, [member]})
    {:reply, :ok, %{s | members: s.members -- [member]}}
  end

  def handle_info({:DOWN, ref, :process, _, _}, s),
    do: {:noreply, %{s | watchers: Map.delete(s.watchers, ref)}}

  defp watch(pid, tag, s),
    do: %{s | watchers: Map.put(s.watchers, Process.monitor(pid), {pid, tag})}

  defp tell(s, news),
    do: for({_ref, {pid, tag}} <- s.watchers, do: send(pid, {:news, tag, news}))
end

defmodule Fix.Membership221.Watcher do
  @moduledoc false
  # Keeps what it is told, the newest first. How it asks:
  #
  #   :late   the members, and then to be told: a join in between is lost
  #   :early  to be told, and then the members: a join in between comes twice
  #   :once   both in one call
  #   :none   as :once, and nothing more when the registry's node is back
  #   :again  as :once, and again then: what an earlier subscription still sends
  #           comes on top of the new snapshot
  #   :full   ... each time with a tag of its own, and without the news of others
  use GenServer

  def init({how, registry}) do
    if how in [:none, :again, :full], do: :ok = :net_kernel.monitor_nodes(true)
    {:ok, %{how: how, registry: registry, tag: 0, told: []}, {:continue, :ask}}
  end

  # (:pg)
  def init(:pg) do
    {:ok, _} = :pg.start_link(:scope221)
    {:ok, %{ref: nil, told: []}}
  end

  def handle_continue(:ask, s), do: {:noreply, ask(s)}

  def handle_call(:ready, _from, s), do: {:reply, :ready, s}

  def handle_cast(:watch, s) do
    {ref, members} = :pg.monitor(:scope221, :red)
    {:noreply, %{s | ref: ref, told: [{:snapshot, members}]}}
  end

  def handle_info({:news, tag, news}, %{tag: tag} = s), do: {:noreply, told(s, news)}
  def handle_info({:news, _, _}, s), do: {:noreply, s}

  def handle_info({:nodeup, _}, %{how: :none, told: [_ | _]} = s), do: {:noreply, s}
  def handle_info({:nodeup, _}, %{how: :full} = s), do: {:noreply, ask(%{s | tag: s.tag + 1})}
  def handle_info({:nodeup, _}, s), do: {:noreply, ask(s)}
  def handle_info({:nodedown, _}, s), do: {:noreply, s}

  def handle_info({ref, what, :red, pids}, %{ref: ref} = s) when what in [:join, :leave],
    do: {:noreply, told(s, {what, pids})}

  defp told(s, news), do: %{s | told: [news | s.told]}

  defp ask(%{how: :late} = s) do
    members = GenServer.call(s.registry, :members)
    :ok = GenServer.call(s.registry, {:watch, 0})
    told(s, {:snapshot, members})
  end

  defp ask(%{how: :early} = s) do
    :ok = GenServer.call(s.registry, {:watch, 0})
    told(s, {:snapshot, GenServer.call(s.registry, :members)})
  end

  defp ask(%{how: :once} = s),
    do: told(s, {:snapshot, GenServer.call(s.registry, {:watch_members, s.tag})})

  defp ask(s) do
    told(s, {:snapshot, GenServer.call(s.registry, {:watch_members, s.tag})})
  catch
    # (the node is not there: nodeup says when it is)
    :exit, _ -> s
  end
end
