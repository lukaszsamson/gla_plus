defmodule Campaign.Dispatch do
  alias Campaign.Index

  def run(from, to, parallel) do
    run(from, to, parallel, fn _, work -> spawn(work) end)
  end

  def run(from, to, parallel, start) do
    # Include the names Registry builds in the model's atom set.
    Index.KeyPartition1 = Registry.Partition.key_name(Index, 1)
    Index.PIDPartition1 = Registry.Partition.pid_name(Index, 1)
    {:ok, _} = Registry.start_link(keys: :duplicate, name: Index, partitions: 2)
    parent = self()

    old =
      start.(from, fn ->
        register(from, :old)
        send(parent, :ready)

        receive do
          {:move, next, caller} ->
            :ok = Registry.unregister(Index, :topic)
            send(next, {:claim, caller})
        end
      end)

    receive do: (:ready -> :ok)

    new =
      start.(to, fn ->
        receive do
          {:claim, caller} ->
            register(to, :new)
            send(caller, :claimed)
            receive do: (:done -> :ok)
        end
      end)

    :ok =
      Registry.dispatch(
        Index,
        :topic,
        fn
          [{^old, :old}] ->
            send(parent, :old)
            send(old, {:move, new, self()})
            receive do: (:claimed -> :ok)

          [{^new, :new}] ->
            send(parent, :new)
        end,
        parallel: parallel
      )

    [{^new, :new}] = Registry.lookup(Index, :topic)
    send(new, :done)
    collect([])
  end

  defp register(bucket, value) do
    Process.put(:bucket, bucket)
    {:ok, partition} = Registry.register(Index, :topic, value)
    true = partition == Process.whereis(Registry.Partition.pid_name(Index, bucket))
  end

  # Only the owner hashes its own pid in this exercise.
  def bucket(pid, 2) when pid == self(), do: Process.get(:bucket)

  defp collect(seen) do
    receive do
      :old -> collect([:old | seen])
      :new -> collect([:new | seen])
    after
      0 -> Enum.reverse(seen)
    end
  end

  def expected(1, 0, false), do: [both: [:old, :new]]
  def expected(from, to, true) when from != to, do: [one: [:old], both: [:old, :new]]
  def expected(_, _, _), do: [one: [:old]]

  def allowed(view, outcomes), do: Enum.any?(outcomes, fn {_, values} -> seen(view, values) end)
  def seen(view, values), do: view.result.c1 == {:ok, values}
end
