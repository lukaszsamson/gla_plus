defmodule Fix.Diagnosis do
  use GenServer
  def init(map), do: {:ok, map}
  def handle_call({:get, key}, _, map), do: {:reply, Map.fetch!(map, key), map}
  def handle_call({:put, key, n}, _, map), do: {:reply, :ok, Map.put(map, key, n)}

  def add(pid, n) do
    old = GenServer.call(pid, {:get, :count}, :infinity)
    GenServer.call(pid, {:put, :count, old + n}, :infinity)
  end

  def toss, do: GlaPlus.Model.choose([true, false])
  def heads(view), do: view.result.coin == {:ok, true}

  def counted(view, n), do: view.state.srv.count == n
end
