# What a duplicate and a unique Registry say of a process that has ended and
# whose entries are still there:
#
#   elixir campaigns/registry/beam/stale.exs
#
# Registry.dispatch/3 and Registry.lookup/2 return what the table has.
# Registry.whereis_name/1, and so a :via name, asks Process.alive?/1. The script holds the partition that cleans
# up (:sys.suspend/1), then does the same without a hold.
{:ok, _} = Registry.start_link(keys: :duplicate, name: Topics)
{:ok, _} = Registry.start_link(keys: :unique, name: Names)

killed = fn registry ->
  parent = self()

  pid =
    spawn(fn ->
      {:ok, _} = Registry.register(registry, :key, :one)
      send(parent, :registered)
      receive do: (:never -> :ok)
    end)

  receive do: (:registered -> :ok)

  fn ->
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    receive do: ({:DOWN, ^ref, _, _, _} -> pid)
  end
end

dispatched = fn ->
  me = self()
  Registry.dispatch(Topics, :key, fn entries -> send(me, {:entries, entries}) end)

  receive do
    {:entries, [{pid, :one}]} -> pid
  after
    0 -> nil
  end
end

# (the partition's exit signal can come after our :DOWN: no order between them)
cleaned = fn registry ->
  true =
    Enum.any?(1..1000, fn _ ->
      gone = Registry.count(registry) == 0
      if not gone, do: Process.sleep(1)
      gone
    end)
end

partition = fn registry -> Process.whereis(Module.concat(registry, PIDPartition0)) end

for registry <- [Topics, Names] do
  kill = killed.(registry)
  :ok = :sys.suspend(partition.(registry))
  pid = kill.()

  case registry do
    Topics ->
      true = dispatched.() == pid and Registry.lookup(Topics, :key) == [{pid, :one}]
      IO.puts("held: dispatch and lookup on duplicate keys give the dead subscriber")

    Names ->
      true = Registry.whereis_name({Names, :key}) == :undefined
      true = Registry.lookup(Names, :key) == [{pid, :one}]
      IO.puts("held: lookup on unique keys gives the dead owner, whereis_name nobody")
  end

  :ok = :sys.resume(partition.(registry))
  cleaned.(registry)
end

runs = 2000

counts =
  Enum.frequencies(
    for _ <- 1..runs do
      kill = killed.(Topics)
      pid = kill.()
      # Begins after the caller knows that the subscriber is dead.
      found = dispatched.()
      cleaned.(Topics)
      if found == pid, do: :dead_subscriber, else: :nobody
    end
  )

IO.puts("not held: #{inspect(counts)} of #{runs} dispatches")
