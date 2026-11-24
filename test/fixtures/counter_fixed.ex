# Fixture 1, repaired: the increment happens inside one callback.
defmodule Fix.CounterFixed do
  use GenServer

  def init(n), do: {:ok, n}
  def handle_call(:inc, _from, n), do: {:reply, :ok, n + 1}
end

defmodule Fix.CounterFixedClient do
  def increment(pid), do: GenServer.call(pid, :inc, :infinity)
end
