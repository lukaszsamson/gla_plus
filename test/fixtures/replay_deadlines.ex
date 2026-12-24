defmodule Fix.Deadlines do
  use GenServer

  def init(:hang), do: receive(do: (:resume -> {:ok, nil}))
  def init(:fast), do: receive(do: (:resume -> {:ok, nil}), after: (100 -> {:ok, nil}))
  def init(owner), do: {:ok, owner}

  def handle_info(:block, owner) do
    send(owner, :blocked)
    receive do: (:go -> {:noreply, owner})
  end

  def terminate(_, nil), do: :ok
  def terminate(reason, owner), do: send(owner, {:done, reason})

  def start(ms), do: GenServer.start_link(__MODULE__, :hang, timeout: ms)
  def idle(_), do: :ok

  def serve(alice) do
    {:ok, worker} = GenServer.start(__MODULE__, self())
    send(worker, :block)
    receive do: (:blocked -> send(alice, {:ready, worker}))
    receive do: (:resume -> send(worker, :go))
    receive do: ({:done, reason} -> reason)
  end

  def stop(bob, ms) do
    worker = receive do: ({:ready, pid} -> pid)

    try do
      GenServer.stop(worker, :shutdown, ms)
    catch
      :exit, {:timeout, {GenServer, :stop, _}} ->
        send(bob, :resume)
        :timeout
    end
  end

  def timely(view, expected), do: view.result.alice != {:ok, expected}
end
