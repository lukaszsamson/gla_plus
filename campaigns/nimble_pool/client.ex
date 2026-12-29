defmodule Campaign.PoolWorker do
  @behaviour NimblePool

  @impl true
  def init_worker(state), do: {:ok, :worker, state}

  @impl true
  def handle_enqueue({:wrap, holder} = command, state) do
    send(holder, {:queued, :wrap})
    {:ok, {:wrapped, command}, state}
  end

  def handle_enqueue({command, holder} = request, state) do
    send(holder, {:queued, command})

    if command == :reject,
      do: handle_enqueue(:reject, state),
      else: {:ok, request, state}
  end

  def handle_enqueue(:reject, state), do: {:skip, %RuntimeError{message: "rejected"}, state}
  def handle_enqueue(command, state), do: {:ok, command, state}

  @impl true
  def handle_checkout({:wrapped, _}, _, worker, state), do: {:ok, :wrapped, worker, state}
  def handle_checkout(:wrap, _, worker, state), do: {:ok, :raw, worker, state}

  def handle_checkout({command, _}, from, worker, state),
    do: handle_checkout(command, from, worker, state)

  def handle_checkout(:skip, _, _, state), do: {:skip, %RuntimeError{message: "rejected"}, state}
  def handle_checkout(_, _, worker, state), do: {:ok, worker, worker, state}
end

defmodule Campaign.Borrower do
  def results(view), do: {view.result.alice, view.result.bob}
  def wrapped(view), do: view.result.alice == {:ok, :wrapped}

  def immediate(pool) do
    result = use_worker(pool, {:wrap, self()})
    receive do: ({:queued, :wrap} -> result)
  end

  def use_worker(pool, command) do
    NimblePool.checkout!(pool, command, fn _, worker -> {worker, worker} end, :infinity)
  rescue
    e in RuntimeError -> e.message
  end

  def wait_for_turn(pool) do
    receive do
      {:go, command, holder} -> use_worker(pool, {command, holder})
    end
  end

  def hold(pool, first, second, command) do
    NimblePool.checkout!(
      pool,
      :hold,
      fn _, worker ->
        send(first, {:go, command, self()})
        receive do: ({:queued, ^command} -> :ok)
        send(second, {:go, :second, self()})
        receive do: ({:queued, :second} -> :ok)
        {:released, worker}
      end,
      :infinity
    )
  end
end
