# Fixture 2, repaired: the server does not wait. It hands the caller's
# reply token to its peer with a cast, and the peer answers the caller.
defmodule Fix.PingFixed do
  use GenServer

  def init(peer), do: {:ok, peer}

  def handle_call(:start, from, peer) do
    GenServer.cast(peer, {:ping, from})
    {:noreply, peer}
  end

  def handle_cast({:ping, from}, peer) do
    GenServer.reply(from, :pong)
    {:noreply, peer}
  end
end

defmodule Fix.PingFixedClient do
  def start(server), do: GenServer.call(server, :start, :infinity)
end
