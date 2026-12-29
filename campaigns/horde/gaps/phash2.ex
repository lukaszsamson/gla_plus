# merkle_map/merkle_tree_impl.ex: hash/1 (range 2^32), horde/uniform_distribution.ex: choose_node/2, libring
defmodule HC.Phash2 do
  def run, do: :erlang.phash2({:a, 1}, 1024)
end
