# NimblePool with one worker: a worker module and clients.
defmodule Fix.NpWorker do
  @behaviour NimblePool

  @impl true
  def init_worker(pool_state), do: {:ok, :worker, pool_state}

  @impl true
  def handle_checkout(:checkout, _from, worker, pool_state), do: {:ok, worker, worker, pool_state}

  # the pool's own count of checkins is the worker state
  @impl true
  def handle_checkin(_client_state, _from, worker, pool_state), do: {:ok, worker, pool_state}
end

defmodule Fix.NpClient do
  # checks the worker out, uses it and checks it in
  def use(pool) do
    NimblePool.checkout!(
      pool,
      :checkout,
      fn _from, worker -> {{:used, worker}, worker} end,
      :infinity
    )
  end

  # ... and tells `other` while it holds the worker
  def use_and_tell(pool, other) do
    NimblePool.checkout!(
      pool,
      :checkout,
      fn _from, worker ->
        send(other, :held)
        {{:used, worker}, worker}
      end,
      :infinity
    )
  end

  # the function given to checkout! fails
  def use_and_fail(pool) do
    NimblePool.checkout!(
      pool,
      :checkout,
      fn _from, _worker -> exit(:client_failed) end,
      :infinity
    )
  end

  # waits until the worker is held, asks for it and dies while it waits
  # (or just after it got the worker: the pool cannot tell which)
  def ask_and_die(pool, killer) do
    receive do
      :held -> :ok
    end

    send(killer, {:kill_me, self()})
    __MODULE__.use(pool)
  end

  def kill do
    receive do
      {:kill_me, pid} -> Process.exit(pid, :kill)
    end

    :killed
  end

  # asks after the others, once told to
  def use_later(pool) do
    receive do
      :go -> :ok
    end

    __MODULE__.use(pool)
  end
end
