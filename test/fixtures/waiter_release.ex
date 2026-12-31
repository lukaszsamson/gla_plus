defmodule Fix.WaiterRelease do
  use GenServer

  @impl true
  def init(recheck), do: {:ok, %{ready: false, waiting: [], recheck: recheck}}

  @impl true
  def handle_call(:ready, _, state), do: {:reply, state.ready, state}

  def handle_call(:subscribe, {pid, _}, state) do
    if state.recheck and state.ready do
      send(pid, :ready)
      {:reply, :ok, state}
    else
      {:reply, :ok, %{state | waiting: [pid | state.waiting]}}
    end
  end

  def handle_call(:open, _, state) do
    for pid <- state.waiting, do: send(pid, :ready)
    {:reply, :ok, %{state | ready: true, waiting: []}}
  end

  def subscribe(server) do
    if GenServer.call(server, :ready) do
      send(self(), :ready)
    else
      GenServer.call(server, :subscribe)
    end
  end

  def open(server), do: GenServer.call(server, :open)

  def serial(server) do
    subscribe(server)
    open(server)
  end

  # One attempt in either order. The receiver stays alive so the final
  # property can see every notification, even a duplicate.
  def requests(_view), do: [:subscription]
  def outcomes(view), do: for(:ready <- view.messages.reader, do: {:subscription, :reply})
  def queued(view), do: match?(%{waiting: [_]}, view.state.gate)
end
