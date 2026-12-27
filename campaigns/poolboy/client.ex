defmodule Campaign.Pool do
  use GenServer

  # The worker is an idle GenServer. Its pid is the resource callers use.
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)

  @impl true
  def init(arg), do: {:ok, arg}

  defp use_worker(ledger, worker) do
    overlap = GenServer.call(ledger, {:enter, worker}, :infinity)
    :ok = GenServer.call(ledger, {:leave, worker}, :infinity)
    if overlap, do: :overlap, else: :ok
  end

  def transaction(pool, ledger) do
    :poolboy.transaction(pool, fn worker -> use_worker(ledger, worker) end, :infinity)
  end

  def failure(pool, ledger) do
    try do
      :poolboy.transaction(pool, fn _worker -> throw(:failed) end)
    catch
      :failed -> transaction(pool, ledger)
    end
  end

  # The borrower exits without checking the worker back in. The pool
  # must eventually give it to the caller, even if it queued first.
  def owner_death(pool, ledger) do
    parent = self()

    spawn(fn ->
      worker = :poolboy.checkout(pool)
      send(parent, {:borrowed, worker})
    end)

    receive do
      {:borrowed, previous} ->
        :poolboy.transaction(pool, fn worker ->
          true = worker == previous
          use_worker(ledger, worker)
        end)
    end
  end

  # Losing the checked-out worker must free capacity, with a new pid.
  def worker_death(pool, ledger) do
    lost = :poolboy.checkout(pool)
    true = Process.exit(lost, :kill)

    :poolboy.transaction(pool, fn worker ->
      true = worker != lost
      use_worker(ledger, worker)
    end)
  end

  # Cancel an already queued checkout. The next transaction must finish.
  def timeout(pool, ledger) do
    worker = :poolboy.checkout(pool, true, :infinity)

    :timed_out =
      try do
        :poolboy.checkout(pool, true, 10)
      catch
        :exit, {:timeout, _} -> :timed_out
      end

    :ok = :poolboy.checkin(pool, worker)
    transaction(pool, ledger)
  end

  # The pool can grant the loan before it receives the caller's cancel.
  # A retry cannot use the same timeout or borrow from overflow.
  def cancel_grant(pool, ledger) do
    result =
      try do
        worker = :poolboy.checkout(pool, true, 0)
        :ok = :poolboy.checkin(pool, worker)
        :granted
      catch
        :exit, {:timeout, _} -> :cancelled
      end

    :ok = transaction(pool, ledger)
    result
  end

  # Keep the regular worker checked out throughout. Losing a second
  # worker should free overflow capacity, even if a waiter got there first.
  def overflow(pool, ledger, kill) do
    regular = :poolboy.checkout(pool)
    extra = :poolboy.checkout(pool)
    true = regular != extra
    :full = :poolboy.checkout(pool, false)
    {:full, 0, 1, 2} = :poolboy.status(pool)

    surplus =
      if kill do
        true = Process.exit(extra, :kill)
        replacement = :poolboy.checkout(pool)
        true = replacement != extra and replacement != regular
        replacement
      else
        extra
      end

    false = GenServer.call(ledger, {:enter, regular})
    :ok = use_worker(ledger, surplus)
    :ok = GenServer.call(ledger, {:leave, regular})
    ref = Process.monitor(surplus)
    :ok = :poolboy.checkin(pool, surplus)
    receive do: ({:DOWN, ^ref, :process, ^surplus, :shutdown} -> :ok)
    {:overflow, 0, 0, 1} = :poolboy.status(pool)
    :ok = :poolboy.checkin(pool, regular)
    {:ready, 1, 0, 0} = :poolboy.status(pool)
    :ok
  end

  # Wait for the second borrower to be using the worker. A stale
  # checkin from the first borrower can return it to the pool again.
  def handoff(pool, ledger, stale) do
    parent = self()
    old = :poolboy.checkout(pool)
    :ok = :poolboy.checkin(pool, old)

    child =
      spawn(fn ->
        :poolboy.transaction(pool, fn worker ->
          true = worker == old
          false = GenServer.call(ledger, {:enter, worker}, :infinity)
          send(parent, :inside)
          receive do: (:release -> :ok)
          :ok = GenServer.call(ledger, {:leave, worker}, :infinity)
        end)

        send(parent, :done)
      end)

    receive do: (:inside -> :ok)
    if stale, do: :poolboy.checkin(pool, old)

    result =
      case :poolboy.checkout(pool, false) do
        :full ->
          :ok

        worker ->
          observed = use_worker(ledger, worker)
          :ok = :poolboy.checkin(pool, worker)
          observed
      end

    send(child, :release)
    receive do: (:done -> result)
  end
end
