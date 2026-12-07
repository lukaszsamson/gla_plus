# One instance on each of two nodes; the holder is the instance on the
# node whose name is the least of the nodes it can see. Each instance
# decides for itself from Node.list/0, when it starts and whenever it is
# told that a node went or came (:net_kernel.monitor_nodes/1).
#
# The argument says what an instance does when a node comes back:
# :recheck decides again, :keep keeps what it has.
defmodule Example.Holder do
  use GenServer

  def init(mode) do
    :ok = :net_kernel.monitor_nodes(true)
    {:ok, {mode, holder?()}}
  end

  def handle_info({:nodedown, _node}, {mode, _}), do: {:noreply, {mode, holder?()}}
  def handle_info({:nodeup, _node}, {:recheck, _}), do: {:noreply, {:recheck, holder?()}}
  def handle_info({:nodeup, _node}, {:keep, holder}), do: {:noreply, {:keep, holder}}

  defp holder?, do: node() == Enum.min([node() | Node.list()])
end

defmodule Example.Operator do
  # takes the link to the other node away, and makes it again
  def partition(other) do
    true = Node.disconnect(node(other))
    true = Node.connect(node(other))
    :ok
  end
end

defmodule Example.HolderLaws do
  # in every state: never two holders
  def at_most_one(view), do: not (holder?(view.state.alpha) and holder?(view.state.beta))

  # when a run has ended: exactly one holder
  def exactly_one(view), do: holder?(view.state.alpha) != holder?(view.state.beta)

  # (nil before init/1 has returned)
  defp holder?({_mode, holder}), do: holder
  defp holder?(nil), do: false
end
