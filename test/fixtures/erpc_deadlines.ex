defmodule Fix.ErpcDeadlines do
  def idle(_), do: :ok
  def site, do: node()

  def later do
    Process.sleep(50)
    :v
  end

  def ahead(_), do: 500
  def behind(_), do: -1000
  def literal(peer), do: call(peer, 1000)
  def relative_to_clock(peer), do: call(peer, System.monotonic_time(:millisecond) + 100)
  def sender(peer), do: send(peer, {:deadline, System.monotonic_time(:millisecond) + 200})

  def from_peer(peer) do
    receive do
      {:deadline, d} -> call(peer, d)
    end
  end

  defp call(peer, d),
    do: caught(fn -> :erpc.call(node(peer), __MODULE__, :later, [], {:abs, d}) end)

  def wait(peer) do
    id = :erpc.send_request(node(peer), &site/0)
    :erpc.wait_response(id, {:abs, 1})
  end

  def collection(peer) do
    col = :erpc.send_request(node(peer), &site/0, :key, :erpc.reqids_new())
    :erpc.receive_response(col, {:abs, 1}, true)
  end

  def multicall(peer), do: :erpc.multicall([node(peer)], &site/0, {:abs, 1})

  def invalid(peer) do
    site = node(peer)
    col = :erpc.reqids_new()

    [
      caught(fn -> :erpc.call(site, __MODULE__, :site, [], {:abs, :later}) end),
      caught(fn -> :erpc.multicall([site], &site/0, -1) end),
      caught(fn -> :erpc.wait_response(col, {:abs, :infinity}, true) end),
      caught(fn -> :erpc.receive_response(col, {:abs, 0, 0}, true) end)
    ]
  end

  defp caught(fun) do
    fun.()
  catch
    :error, {:erpc, reason} -> reason
  end
end
