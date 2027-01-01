# For the scan of generated TLA+ (test/process_names_test.exs): a server, a
# client that starts a supervisor with a child, and a function that every law takes.
defmodule Fix.LawNames do
  use GenServer

  def start_link(n), do: GenServer.start_link(__MODULE__, n)
  def init(n), do: {:ok, n}
  def handle_call(:read, _from, n), do: {:reply, n, n}

  def run do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    {:ok, _} = DynamicSupervisor.start_child(sup, {__MODULE__, 0})
    :ok
  end

  def f(_view), do: []
  def f(_view, _instance), do: []
  def f(_view, _instance, _key), do: []
end
