defmodule Campaign.RegistryLock do
  alias Campaign.Index

  def run(restart), do: run(restart, nil)

  def run(restart, ledger) do
    {:ok, _} = Registry.start_link(keys: :unique, name: Index, partitions: 1)
    partition = Process.whereis(Index.PIDPartition0)
    parent = self()
    table = :ets.new(:inside, [:public])

    holder =
      spawn(fn ->
        Registry.lock(Index, :key, fn ->
          if ledger != nil, do: GenServer.call(ledger, {:enter, :key})
          :ets.insert(table, {:held, true})
          send(parent, :entered)
          receive do: (:release -> :ok)
          :ets.delete(table, :held)
          if ledger != nil, do: GenServer.call(ledger, {:leave, :key})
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
      overlap =
        Registry.lock(Index, :key, fn ->
          if ledger != nil, do: GenServer.call(ledger, {:enter, :key})
          seen = :ets.member(table, :held)
          if ledger != nil, do: GenServer.call(ledger, {:leave, :key})
          seen
        end)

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
