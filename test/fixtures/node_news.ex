# net_kernel:monitor_nodes/1 and global:trans (test/step91_node_news_test.exs):
# clients for two nodes, each given the pid of the other.
defmodule Fix.NodeNews do
  # subscribes, and is told of the peer going and coming back
  def watcher(other) do
    :ok = :net_kernel.monitor_nodes(true)
    send(other, :ready)
    down = receive do: ({:nodedown, n} -> n)
    up = receive do: ({:nodeup, n} -> n)
    :ok = :net_kernel.monitor_nodes(false)
    {down == node(other), up == node(other), down}
  end

  # the side that disconnects is told as well
  def breaker(other) do
    :ok = :net_kernel.monitor_nodes(true)
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(other))
    down = receive do: ({:nodedown, n} -> n)
    true = Node.connect(node(other))
    up = receive do: ({:nodeup, n} -> n)
    {down == node(other), up == node(other), Node.list() == [node(other)]}
  end

  # no subscription: nothing arrives
  def bystander(other) do
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(other))
    true = Node.connect(node(other))

    receive do
      m -> {:got, m}
    after
      0 -> :nothing
    end
  end

  # a transaction on both nodes; the one that is refused is aborted
  def racer(other) do
    :global.trans({:res, self()}, fn -> :in end, [node(), node(other)], 0)
  end

  # the function raises: the lock is given back
  def thrower(other) do
    got =
      try do
        :global.trans({:res, self()}, fn -> raise "boom" end, [node(), node(other)], 0)
      rescue
        RuntimeError -> :raised
      end

    send(other, :go)
    got
  end

  def follower(other) do
    receive do: (:go -> :ok)
    :global.trans({:res, self()}, fn -> :in end, [node(), node(other)], 0)
  end
end
