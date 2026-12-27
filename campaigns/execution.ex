# For the Registry.lock and Poolboy campaigns. The ledger lives outside
# the service granting access. A release removes just one occurrence.
defmodule Campaign.Execution do
  use GenServer

  @impl true
  def init(_), do: {:ok, []}

  @impl true
  def handle_call({:enter, key}, _from, active),
    do: {:reply, key in active, [key | active]}

  def handle_call({:leave, key}, _from, active),
    do: {:reply, :ok, :lists.delete(key, active)}

  def active(view), do: view.state.ledger || []
  def busy(view), do: active(view) != []
  def idle(view), do: active(view) == []
end
