# Fixture 1, buggy: the client reads, then writes read + 1.
# Two clients can both read the old value, and one increment is lost.
defmodule Fix.Counter do
  use GenServer

  def init(n), do: {:ok, n}
  def handle_call(:read, _from, n), do: {:reply, n, n}
  def handle_call({:write, value}, _from, _n), do: {:reply, :ok, value}
end

defmodule Fix.CounterClient do
  def increment(pid) do
    n = GenServer.call(pid, :read, :infinity)
    GenServer.call(pid, {:write, n + 1}, :infinity)
  end
end
