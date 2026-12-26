defmodule Campaign.RegistryLock do
  alias Campaign.Index

  def run(restart) do
    {:ok, _} = Registry.start_link(keys: :unique, name: Index, partitions: 1)
    partition = Process.whereis(Index.PIDPartition0)
    parent = self()
    table = :ets.new(:inside, [:public])

    holder =
      spawn(fn ->
        Registry.lock(Index, :key, fn ->
          :ets.insert(table, {:held, true})
          send(parent, :entered)
          receive do: (:release -> :ok)
          :ets.delete(table, :held)
        end)

        send(parent, :left)
      end)

    receive do: (:entered -> :ok)

    if restart do
      Process.exit(partition, :kill)
      Process.sleep(1)
      replacement = Process.whereis(Index.PIDPartition0)
      true = is_pid(replacement) and replacement != partition
    end

    spawn(fn ->
      overlap = Registry.lock(Index, :key, fn -> :ets.member(table, :held) end)
      send(parent, {:second, overlap})
    end)

    # Let the contender run until it finishes or waits for the holder.
    Process.sleep(1)
    send(holder, :release)
    receive do: (:left -> :ok)
    receive do: ({:second, overlap} -> overlap)
  end

  def exclusive(view), do: view.result.c1 != {:ok, true}
end
