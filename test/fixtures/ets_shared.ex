# A table created by one process and read by another: not modelled yet.
defmodule Fix.EtsShared do
  use GenServer

  def init(_) do
    t = :ets.new(:shared, [:set, :public])
    :ets.insert(t, {:k, 1})
    {:ok, t}
  end

  def handle_call(:table, _from, t), do: {:reply, t, t}
end

defmodule Fix.EtsSharedClient do
  def peek(server) do
    t = GenServer.call(server, :table, :infinity)
    :ets.lookup(t, :k)
  end
end
