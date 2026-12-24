# A primary that confirms a write and then sends it to its replica, and
# a session that writes to the primary and reads from the replica. The
# read can be there before the write is.
defmodule Example.Primary do
  use GenServer

  def init(replica), do: {:ok, {replica, 0}}

  def handle_call(:write, _from, {replica, version}),
    do: {:reply, version + 1, {replica, version + 1}, {:continue, :replicate}}

  # answered when the writes confirmed before have been sent
  def handle_call(:sync, _from, state), do: {:reply, :ok, state}

  def handle_continue(:replicate, {replica, version} = state) do
    GenServer.cast(replica, {:replicate, version})
    {:noreply, state}
  end
end

defmodule Example.Replica do
  use GenServer

  # the version it has, and the readers that wait for a later one
  def init(_), do: {:ok, {0, []}}

  def handle_call({:read, at_least}, from, {version, waiting}) do
    if version >= at_least,
      do: {:reply, version, {version, waiting}},
      else: {:noreply, {version, [{from, at_least} | waiting]}}
  end

  def handle_cast({:replicate, version}, {_older, waiting}) do
    {ready, later} = Enum.split_with(waiting, fn {_from, at_least} -> version >= at_least end)
    Enum.each(ready, fn {from, _} -> GenServer.reply(from, version) end)
    {:noreply, {version, later}}
  end
end

defmodule Example.Session do
  # Each returns what it wrote and read, in order.

  # the bug: reads whatever the replica has
  def write_and_read(primary, replica) do
    written = GenServer.call(primary, :write)
    history(written, GenServer.call(replica, {:read, 0}))
  end

  # the repair: asks for at least what it has written
  def write_and_read_own(primary, replica) do
    written = GenServer.call(primary, :write)
    history(written, GenServer.call(replica, {:read, written}))
  end

  # the first, with the write on the replica before the read
  def write_wait_and_read(primary, replica) do
    written = GenServer.call(primary, :write)
    :ok = GenServer.call(primary, :sync)
    history(written, GenServer.call(replica, {:read, 0}))
  end

  defp history(written, read), do: [{:write, :alice, :key, written}, {:read, :alice, :key, read}]
end

defmodule Example.SessionLaws do
  def history(view), do: elem(view.result.alice, 1)

  # for cover: the primary has the write, and the next thing the
  # replica, which does not, will handle is the read
  def read_overtakes(view) do
    case {view.state.primary, view.state.replica, view.messages.replica} do
      {{_, 1}, {0, _}, [{:call, {:read, _}} | _]} -> true
      _ -> false
    end
  end
end
