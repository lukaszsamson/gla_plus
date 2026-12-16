# The link of two real nodes after a send over one that is gone
# (test/two_nodes_auto_connect_test.exs). Real nodes only.
defmodule Fix.AutoConnect do
  # cuts the link, sends, and says which nodes are linked after that and
  # after Node.connect/1
  def cuts(other) do
    true = Node.disconnect(node(other))
    send(other, :hi)
    Process.sleep(500)
    after_send = Node.list()
    true = Node.connect(node(other))
    {after_send, Node.list()}
  end

  def waits(_other) do
    receive do
      :hi -> :hi
    after
      2_000 -> :nothing
    end
  end
end
