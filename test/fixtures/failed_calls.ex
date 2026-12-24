# Calls and starts that end without an answer, one way each (step 182).
defmodule Fix.FailedCalls.Server do
  use GenServer

  def init(:never_ready), do: receive(do: (:never_sent -> {:ok, nil}))
  def init(arg), do: {:ok, arg}

  def handle_call(:no_answer, _from, state), do: {:noreply, state}
  def handle_call({:stop, reason}, _from, state), do: {:stop, reason, state}
end

defmodule Fix.FailedCalls do
  alias Fix.FailedCalls.Server

  def call(server, request), do: GenServer.call(server, request, 100)

  def caught(server, request) do
    GenServer.call(server, request, 100)
  catch
    :exit, {reason, _} -> {:caught, reason}
  end

  def start, do: GenServer.start(Server, :never_ready, timeout: 50)

  # (false at every end, for a trace of the whole run)
  def no_end(_view), do: false
end
