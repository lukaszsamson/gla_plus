# Fixtures 4 and 5: message ordering.
defmodule Fix.Worker do
  use GenServer

  def init(state), do: {:ok, state}
  def handle_cast(:set, _state), do: {:noreply, :set}
  def handle_call(:get, _from, state), do: {:reply, state, state}
  def handle_call(:set_now, _from, _state), do: {:reply, :ok, :set}
end

# Forwards a request to the worker, by cast or by call.
defmodule Fix.Relay do
  use GenServer

  def init(worker), do: {:ok, worker}

  def handle_cast(:forward, worker) do
    GenServer.cast(worker, :set)
    {:noreply, worker}
  end

  def handle_call(:forward_now, _from, worker) do
    :ok = GenServer.call(worker, :set_now, :infinity)
    {:reply, :ok, worker}
  end
end

defmodule Fix.RelayClient do
  # Buggy: assumes the relayed cast reaches the worker before our own call.
  # They come from different senders, so the worker may see the call first.
  def set_via_relay_then_get(relay, worker) do
    GenServer.cast(relay, :forward)
    GenServer.call(worker, :get, :infinity)
  end

  # Fine: both messages come from this process, so they arrive in order.
  def set_directly_then_get(worker) do
    GenServer.cast(worker, :set)
    GenServer.call(worker, :get, :infinity)
  end

  # Repaired: wait for the relay, which waited for the worker.
  def set_via_relay_sync_then_get(relay, worker) do
    :ok = GenServer.call(relay, :forward_now, :infinity)
    GenServer.call(worker, :get, :infinity)
  end
end
