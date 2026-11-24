# A "repair" that removes the deadlock by not doing the work: nothing
# blocks, but no client ever gets its answer.
defmodule Fix.PingLazy do
  use GenServer

  def init(peer), do: {:ok, peer}

  def handle_call(:start, from, peer) do
    GenServer.cast(peer, {:ping, from})
    {:noreply, peer}
  end

  def handle_cast({:ping, _from}, peer), do: {:noreply, peer}
end

defmodule Fix.PingLazyClient do
  def start(server), do: GenServer.call(server, :start, :infinity)
end
