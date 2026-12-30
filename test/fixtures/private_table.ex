defmodule Fix.PrivateTable do
  # The BEAM run uses messages to force the interleaving. In the model the
  # same interleaving must be reachable without those extra scheduling points.
  def open(sync) do
    owner = self()
    t = :ets.new(:t, [:private])
    :ets.insert(t, {:k, 1})

    reader =
      spawn(fn ->
        a = lookup(t)

        if sync do
          send(owner, :first)
          receive do: (:go -> :ok)
        end

        send(owner, {:seen, {a, lookup(t)}})
      end)

    if sync, do: receive(do: (:first -> :ok))
    :ets.setopts(t, {:protection, :protected})
    if sync, do: send(reader, :go)
    receive do: ({:seen, seen} -> seen)
  end

  defp lookup(t) do
    :ets.lookup(t, :k)
  rescue
    ArgumentError -> :refused
  end

  def close(sync) do
    owner = self()
    t = :ets.new(:t, [:private])

    reader =
      spawn(fn ->
        if sync, do: receive(do: (:go -> :ok))
        seen = {:ets.info(t, :name), Process.whereis(:gla_private_closed) == nil}
        if sync, do: send(owner, :read)
        send(owner, {:seen, seen})
      end)

    :ets.delete(t)

    if sync do
      send(reader, :go)
      receive do: (:read -> :ok)
    end

    Process.register(self(), :gla_private_closed)
    receive do: ({:seen, seen} -> seen)
  end
end
