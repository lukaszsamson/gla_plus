defmodule Campaign.Entries do
  use GenServer
  @registry Campaign.Index

  def init(value), do: {:ok, value}
  def handle_call(:read, _, value), do: {:reply, value, value}

  def run(mode), do: run(mode, 1, fn _ -> :ok end)

  def run(mode, partitions, gate) do
    keys = if mode in [:dispatch, :duplicates], do: :duplicate, else: :unique
    {:ok, _} = Registry.start_link(name: @registry, keys: keys, partitions: partitions)
    check(mode, gate)
  end

  # A dispatch callback may still hold the old list when unregister returns.
  defp check(:dispatch, gate) do
    {:ok, _} = Registry.register(@registry, :topic, :old)
    owner = self()

    spawn(fn ->
      gate.(:dispatch)

      Registry.dispatch(@registry, :topic, fn [{pid, :old}] ->
        send(pid, {:snapshot, self()})
        receive do: (:proceed -> send(pid, :delivered))
      end)

      send(owner, :done)
    end)

    gate.(:remove)
    :ok = Registry.unregister(@registry, :topic)
    gate.(:removed)
    [] = Registry.lookup(@registry, :topic)

    receive do
      {:snapshot, reader} ->
        send(reader, :proceed)
        receive do: (:delivered -> :ok)
        receive do: (:done -> :late)

      :done ->
        :empty
    end
  end

  # Hold both registrations until the read so that a dead process cannot
  # turn a lost entry into a legitimate removal.
  defp check(:duplicates, gate) do
    parent = self()

    for id <- [:a, :b] do
      spawn(fn ->
        gate.(id)
        {:ok, _} = Registry.register(@registry, :topic, id)
        send(parent, {:ready, self()})
        receive do: (:done -> :ok)
      end)
    end

    first = receive do: ({:ready, p} -> p)
    second = receive do: ({:ready, p} -> p)
    entries = Registry.lookup(@registry, :topic)
    :ok = Registry.dispatch(@registry, :topic, fn batch -> send(parent, {:batch, batch}) end)
    delivered = collect([])
    send(first, :done)
    send(second, :done)
    {values(entries), values(delivered)}
  end

  defp check(:reclaim, gate) do
    parent = self()

    old =
      spawn(fn ->
        {:ok, partition} = Registry.register(@registry, :key, :old)
        send(parent, {:registered, partition})
        receive do: (:never -> :ok)
      end)

    partition = receive do: ({:registered, pid} -> pid)
    gate.({:registered, partition})
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    receive do: ({:DOWN, ^ref, :process, ^old, :killed} -> :ok)

    # Reclaim through Registry itself, before the old owner's EXIT has
    # necessarily been processed by its partition.
    {:ok, _} = Registry.register(@registry, :key, :new)
    gate.({:reclaimed, partition})
    Process.sleep(1)
    [{^parent, :new}] = Registry.lookup(@registry, :key)
    Registry.keys(@registry, old)
  end

  defp check(:replace, _gate) do
    name = {:via, Registry, {@registry, :key}}
    {:ok, old} = GenServer.start(__MODULE__, :old, name: name)
    :old = GenServer.call(name, :read)
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    receive do: ({:DOWN, ^ref, :process, ^old, :killed} -> :ok)
    {:ok, new} = GenServer.start(__MODULE__, :new, name: name)
    :new = GenServer.call(name, :read)
    [{^new, _}] = Registry.lookup(@registry, :key)
    GenServer.stop(new)
    Registry.whereis_name({@registry, :key})
  end

  defp collect(entries) do
    receive do
      {:batch, batch} -> collect(batch ++ entries)
    after
      0 -> entries
    end
  end

  defp values(entries), do: Enum.sort(for {_, v} <- entries, do: v)

  def seen(view, value), do: view.result.c1 == {:ok, value}
  def dispatch(view), do: seen(view, :late) or seen(view, :empty)
  def fresh(view), do: seen(view, :empty)
end
