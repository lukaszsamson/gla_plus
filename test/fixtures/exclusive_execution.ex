defmodule Fix.Exclusive do
  use GenServer

  @impl true
  def init(_), do: {:ok, []}

  @impl true
  def handle_call({:enter, key, check}, _from, active) do
    if check and key in active do
      {:reply, :busy, active}
    else
      {:reply, :ok, [key | active]}
    end
  end

  def handle_call({:leave, key}, _from, active),
    do: {:reply, :ok, :lists.delete(key, active)}

  def run(server, key, check) do
    case GenServer.call(server, {:enter, key, check}) do
      :busy -> :busy
      :ok -> GenServer.call(server, {:leave, key})
    end
  end

  def active(view), do: view.state.ledger || []
  def together(view), do: length(active(view)) == 2
  def busy(view), do: active(view) != []
  def idle(view), do: active(view) == []
end
