# The link of two real nodes after a send over one that is gone
# (test/two_nodes_auto_connect_test.exs). Real nodes only.
defmodule Fix.AutoConnect do
  # cuts the link, sends, and says which nodes are linked after that and
  # after Node.connect/1
  def cuts(other) do
    true = Node.disconnect(node(other))
    send(other, :hi)
    after_send = links(200)
    true = Node.connect(node(other))
    send(other, :over)
    {after_send, Node.list()}
  end

  # (when there is one, or two seconds later)
  defp links(looks) do
    if Node.list() == [] and looks > 0 do
      Process.sleep(10)
      links(looks - 1)
    else
      Node.list()
    end
  end

  # (the second message is sent when the nodes are connected in any case)
  def waits(_other) do
    receive do
      :hi -> :hi
      :over -> :nothing
    end
  end
end
