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

  def post(to, msg), do: send(to, msg)

  def take do
    first =
      receive do
        m -> m
      end

    receive do
      second -> {first, second}
    end
  end

  def in_order(view), do: view.result.reader == {:ok, {:first, :second}}

  def skip do
    receive do
      :second -> :ok
    end

    receive do
      :first -> :ok
    end
  end

  def never(_), do: false

  def watch do
    Process.flag(:trap_exit, true)

    pid =
      spawn(fn ->
        receive do
          :go -> :ok
        end
      end)

    ref = Process.monitor(pid)
    Process.link(pid)
    Process.send_after(pid, :go, 1)

    receive do
      {:DOWN, ^ref, :process, ^pid, _} -> :ok
    end
  end
end
