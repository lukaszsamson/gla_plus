# A counter, and a client that increments it by reading and then writing.
# Two clients can both read the old value: one increment is lost.
defmodule Example.Counter do
  use GenServer

  def init(n), do: {:ok, n}
  def handle_call(:read, _from, n), do: {:reply, n, n}
  def handle_call({:write, value}, _from, _n), do: {:reply, :ok, value}
  def handle_call(:inc, _from, n), do: {:reply, :ok, n + 1}
end

defmodule Example.Client do
  # the bug: two calls, and another client can run between them
  def increment(counter) do
    n = GenServer.call(counter, :read)
    GenServer.call(counter, {:write, n + 1})
  end

  # the repair: one call
  def increment_atomically(counter), do: GenServer.call(counter, :inc)
end
