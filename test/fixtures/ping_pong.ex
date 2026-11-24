# Fixture 2, buggy: each server, asked to :start, calls its peer and waits
# forever. If both are started, each waits for the other.
defmodule Fix.Ping do
  use GenServer

  def init(peer), do: {:ok, peer}

  def handle_call(:start, _from, peer) do
    answer = GenServer.call(peer, :ping, :infinity)
    {:reply, answer, peer}
  end

  def handle_call(:ping, _from, peer), do: {:reply, :pong, peer}
end

defmodule Fix.PingClient do
  def start(server), do: GenServer.call(server, :start, :infinity)
end
