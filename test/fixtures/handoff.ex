defmodule Fix.Handoff do
  use GenServer

  def init({successor, mode}), do: {:ok, {successor, mode}}

  def handle_call(:accept, _from, state), do: {:reply, {[:a, :b], [:a]}, state}

  def terminate(:shutdown, {successor, mode}) do
    ids =
      case mode do
        :ok -> [:b]
        :drop -> []
        :duplicate -> [:a]
      end

    send(successor, {:take, ids})
    :ok
  end

  def client(worker) do
    receipt = GenServer.call(worker, :accept)
    :ok = GenServer.stop(worker, :shutdown)
    receipt
  end

  def successor, do: receive(do: ({:take, ids} -> ids))

  def accepted(view) do
    {:ok, {ids, _}} = view.result.client
    ids
  end

  def completed(view) do
    {:ok, {_, ids}} = view.result.client
    ids
  end

  def handed_on(view) do
    {:ok, ids} = view.result.successor
    ids
  end
end
