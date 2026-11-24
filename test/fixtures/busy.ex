# Fixture 5: a cast arrives while the server waits for a nested call's
# reply. The server must take the reply, leave the cast queued, and handle
# the cast only after the callback has returned.
defmodule Fix.Busy do
  use GenServer

  def init(helper), do: {:ok, {helper, []}}

  def handle_call(:work, _from, {helper, log}) do
    answer = GenServer.call(helper, :help, :infinity)
    {:reply, answer, {helper, [:worked | log]}}
  end

  def handle_call(:log, _from, {_helper, log} = state), do: {:reply, log, state}

  def handle_cast(:note, {helper, log}), do: {:noreply, {helper, [:noted | log]}}
end

defmodule Fix.Helper do
  use GenServer

  def init(_), do: {:ok, nil}
  def handle_call(:help, _from, state), do: {:reply, :helped, state}
end

defmodule Fix.BusyClient do
  def work(server), do: GenServer.call(server, :work, :infinity)
  def note(server), do: GenServer.cast(server, :note)
end
