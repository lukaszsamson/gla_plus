defmodule Replacement.Worker do
  use GenServer
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)
  def init(arg), do: {:ok, arg}
  def handle_call(:ping, _from, state), do: {:reply, self(), state}
end

defmodule Replacement.Loans do
  def fill(pool, which) do
    regular = :poolboy.checkout(pool)
    overflow = :poolboy.checkout(pool)
    true = regular != overflow
    {:full, 0, 1, 2} = :poolboy.status(pool)
    if which == :regular, do: {regular, overflow}, else: {overflow, regular}
  end

  def holder(pool, waiter, which) do
    {lost, survivor} = fill(pool, which)
    queue(pool, waiter)
    true = Process.exit(lost, :kill)
    finish(pool, waiter, lost, survivor)
  end

  def finish(pool, waiter, lost, survivor) do
    received = receive do: ({:granted, worker} -> worker)
    true = received != lost and received != survivor
    # The borrower's single late checkin must not free a new loan.
    :ok = :poolboy.checkin(pool, lost)
    :full = :poolboy.checkout(pool, false)
    {:full, 0, 1, 2} = :poolboy.status(pool)
    ref = Process.monitor(survivor)
    :ok = :poolboy.checkin(pool, survivor)
    receive do: ({:DOWN, ^ref, :process, ^survivor, :shutdown} -> :ok)
    {:overflow, 0, 0, 1} = :poolboy.status(pool)
    send(waiter, :release)
    receive do: (:returned -> :ok)
    ^received = :poolboy.checkout(pool)
    ^received = GenServer.call(received, :ping)
    :ok = :poolboy.checkin(pool, received)
    {:ready, 1, 0, 0} = :poolboy.status(pool)
    :recovered
  end

  def waiter(pool) do
    holder = receive do: ({:start, pid} -> pid)

    :ok =
      :poolboy.transaction(pool, fn worker ->
        ^worker = GenServer.call(worker, :ping)
        send(holder, {:granted, worker})
        receive do: (:release -> :ok)
      end)

    {:ready, 1, 0, 0} = :poolboy.status(pool)
    send(holder, :returned)
    :served
  end

  defp queue(pool, waiter) do
    send(waiter, {:start, self()})
    # With a quiet clock the waiter blocks on checkout before the timer.
    Process.sleep(1)
    1 = :queue.len(elem(:sys.get_state(pool), 3))
  end

  # Race a normal checkin with an independent failure of that worker.
  def race(pool, waiter) do
    {lost, survivor} = fill(pool, :regular)
    queue(pool, waiter)
    :ok = :poolboy.checkin(pool, lost)
    kill(lost)
    recover(pool, waiter, lost, survivor)
  end

  def kill(lost) do
    ref = Process.monitor(lost)
    true = Process.exit(lost, :kill)
    receive do: ({:DOWN, ^ref, :process, ^lost, :killed} -> :ok)
  end

  def observe(pool) do
    holder = receive do: ({:start, pid} -> pid)
    worker = :poolboy.checkout(pool)
    send(holder, {:granted, worker, Process.alive?(worker)})
    receive do: (:release -> :ok)
    :ok = :poolboy.checkin(pool, worker)
    _ = :poolboy.status(pool)
    send(holder, :returned)
    :returned
  end

  def recover(pool, waiter, lost, survivor) do
    result =
      receive do
        {:granted, ^lost, true} -> :alive
        {:granted, ^lost, false} -> :dead
        {:granted, other, true} when other != survivor -> :fresh
      end

    send(waiter, :release)
    receive do: (:returned -> :ok)
    {:overflow, 0, 0, 1} = :poolboy.status(pool)
    fresh = :poolboy.checkout(pool)
    true = fresh != lost and fresh != survivor
    ^fresh = GenServer.call(fresh, :ping)
    :full = :poolboy.checkout(pool, false)
    :ok = :poolboy.checkin(pool, fresh)
    :ok = :poolboy.checkin(pool, survivor)
    {:ready, 1, 0, 0} = :poolboy.status(pool)
    result
  end

  def live(view), do: view.result.holder != {:ok, :dead}
  def observed(view), do: view.result.holder

  def queued(view) do
    case view.state.pool do
      {:state, _, _, waiting, _, _, _, _, _} -> waiting != {[], []}
      _ -> false
    end
  end
end
