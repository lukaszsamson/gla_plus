# A lost update between two processes started during the run: a counter
# (a GenServer) and two workers that each read it and write it back plus
# one. The starter ends with exit(:lost_update) when an update was lost.
# Run as it is the second worker starts after the first is done, nearly
# always; the model finds the schedule in which it does not.
defmodule Fix.RS.Counter do
  use GenServer

  def init(n), do: {:ok, n}
  def handle_call(:read, _from, n), do: {:reply, n, n}
  def handle_call({:write, v}, _from, _n), do: {:reply, :ok, v}
end

defmodule Fix.RS do
  def run do
    {:ok, c} = GenServer.start_link(Fix.RS.Counter, 0)
    me = self()

    worker = fn ->
      n = GenServer.call(c, :read)
      :ok = GenServer.call(c, {:write, n + 1})
      send(me, :done)
    end

    spawn_link(worker)
    # the starter is busy for a while before it starts the second worker:
    # left to itself the first one is done by then
    for _ <- 1..4, do: GenServer.call(c, :read)
    spawn_link(worker)

    receive(do: (:done -> :ok))
    receive(do: (:done -> :ok))

    case GenServer.call(c, :read) do
      2 -> :fine
      1 -> exit(:lost_update)
    end
  end
end
