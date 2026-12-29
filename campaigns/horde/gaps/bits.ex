# merkle_map/merkle_tree_impl.ex: the path in the tree is the hash, one bit at a time
defmodule HC.Bits do
  def run, do: walk(<<5::size(4)>>)
  defp walk(<<bit::size(1), rest::bits>>), do: [bit | walk(rest)]
  defp walk(<<>>), do: []
end
