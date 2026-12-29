# The hash of a term of the run. (That of a constant is known since step 209.)
# merkle_map/merkle_tree_impl.ex: hash/1 (range 2^32), horde/uniform_distribution.ex: choose_node/2, libring
defmodule HC.Phash2 do
  def run(key), do: :erlang.phash2(key, 1024)
end
