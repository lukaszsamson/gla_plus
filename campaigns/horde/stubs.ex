# What the model has in the place of functions that it cannot run. The README
# says what each one leaves out.
defmodule HC.Stubs do
  # :telemetry.execute/3: nobody listens
  def execute(_event, _measurements, _metadata), do: :ok

  # :rand.uniform/1: the id of a CRDT replica and the id of a child. Never
  # drawn twice: the node and how many the process has drawn.
  def fresh(_max) do
    n = Process.get(:hc_ids, 0) + 1
    Process.put(:hc_ids, n)
    {node(), n}
  end

  # System.monotonic_time/1 where the CRDT stamps a write. Rises with every
  # write of one replica. Between nodes it says nothing, on the BEAM neither
  # (each VM has its own origin): the origin of :right is the later one, so
  # that of two concurrent writes the one of :right wins.
  def stamp(_unit) do
    n = Process.get(:hc_stamps, 0) + 1
    Process.put(:hc_stamps, n)
    if(node() == :right, do: 1000, else: 0) + n
  end

  # the other order: that of :left wins (WINNER=left)
  def stamp_left(_unit) do
    n = Process.get(:hc_stamps, 0) + 1
    Process.put(:hc_stamps, n)
    if(node() == :left, do: 1000, else: 0) + n
  end

  # MerkleMap, the hash tree that finds the keys on which two replicas differ:
  # here the map itself, compared in one round and without collisions.
  def identity(mm), do: mm
  def put(mm, k, v), do: %{mm | map: Map.put(mm.map, k, v)}
  def delete(mm, k), do: %{mm | map: Map.delete(mm.map, k)}
  def prepare(mm, _depth), do: {:continue, mm.map}

  def continue(theirs, mm, _depth) do
    ours = mm.map
    keys = Enum.uniq(Map.keys(theirs) ++ Map.keys(ours))
    {:ok, Enum.filter(keys, fn k -> Map.fetch(theirs, k) != Map.fetch(ours, k) end)}
  end
end
