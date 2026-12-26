# :maps.from_keys/2 (also as Map.from_keys/2) is native code.
defmodule DS.FromKeys do
  def run, do: Map.from_keys([:a, :b], [])
end
