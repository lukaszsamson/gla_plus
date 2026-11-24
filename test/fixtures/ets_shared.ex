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

# The same with a named table, which is what Phoenix.Tracker.Shard.dirty_list
# does; and two processes that want the same name.
defmodule Fix.EtsNamed do
  use GenServer

  def init(_) do
    :ets.new(:gla_named, [:set, :protected, :named_table])
    :ets.insert(:gla_named, {:k, 1})
    {:ok, nil}
  end

  def handle_call(:ping, _from, s), do: {:reply, :pong, s}
end

defmodule Fix.EtsNamedClient do
  def peek(server) do
    :pong = GenServer.call(server, :ping, :infinity)
    :ets.lookup(:gla_named, :k)
  end

  def clash(server) do
    :pong = GenServer.call(server, :ping, :infinity)
    :ets.new(:gla_named, [:named_table])
  end
end
