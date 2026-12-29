# A child whose start function is GenServer.start_link/2 itself, without a module between
# (horde/signal_shutdown.ex: child_spec/1).
defmodule HC.GenServerChild do
  use GenServer
  def init(arg), do: {:ok, arg}

  def run do
    child = %{id: :a, start: {GenServer, :start_link, [__MODULE__, 1]}}
    {:ok, sup} = Supervisor.start_link([child], strategy: :one_for_one)
    length(Supervisor.which_children(sup))
  end
end
