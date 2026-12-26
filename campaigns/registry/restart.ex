defmodule Campaign.RegistryRestart do
  alias Campaign.Index

  def run(kind), do: run(kind, fn _ -> Process.sleep(1) end)

  def run(kind, wait) do
    Index.KeyPartition1 = Registry.Partition.key_name(Index, 1)
    Index.PIDPartition1 = Registry.Partition.pid_name(Index, 1)
    Process.flag(:trap_exit, true)
    {:ok, _} = Registry.start_link(keys: kind, name: Index, partitions: 2)
    me = self()
    zero = Process.whereis(Index.PIDPartition0)
    one = Process.whereis(Index.PIDPartition1)
    {:ok, ^one} = Registry.register(Index, :topic, :before)
    [{^me, :before}] = Registry.lookup(Index, :topic)

    Process.exit(zero, :kill)
    wait.(zero)

    first = Process.whereis(Index.PIDPartition0)
    second = Process.whereis(Index.PIDPartition1)
    true = is_pid(first) and first != zero and Process.alive?(first)
    true = is_pid(second) and Process.alive?(second)

    case kind do
      :unique ->
        false = Process.alive?(one)
        true = second != one
        [] = Registry.lookup(Index, :topic)
        [] = Registry.keys(Index, me)
        {:ok, ^second} = Registry.register(Index, :topic, :after)
        [{^me, :after}] = Registry.lookup(Index, :topic)
        [:topic] = Registry.keys(Index, me)
        :registered_again

      :duplicate ->
        ^one = second
        [{^me, :before}] = Registry.lookup(Index, :topic)
        [:topic] = Registry.keys(Index, me)
        :retained
    end
  end

  def bucket(pid, 2) when pid == self(), do: 1
  def bucket(:topic, 2), do: 1

  def seen(view, value), do: view.result.c1 == {:ok, value}
end
