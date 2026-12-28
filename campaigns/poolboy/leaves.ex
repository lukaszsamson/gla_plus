defmodule Campaign.PoolLeaves do
  # One operation of a borrower: ask for the worker with a time limit, or use
  # it in a transaction that fails.
  alias GlaPlus.Operation

  # Another process has the worker, and gives it back at any moment.
  def run(pool, :timeout) do
    parent = self()

    spawn(fn ->
      worker = :poolboy.checkout(pool, true, :infinity)
      send(parent, :held)
      :ok = :poolboy.checkin(pool, worker)
      send(parent, :returned)
    end)

    receive do: (:held -> :ok)
    result = Operation.run(:borrow, fn -> borrow(pool) end)
    receive do: (:returned -> :ok)
    {:ready, 1, 0, 0} = :gen_server.call(pool, :status, :infinity)
    result
  end

  def run(pool, :failure) do
    result =
      try do
        Operation.run(:borrow, fn ->
          :poolboy.transaction(pool, fn _worker -> throw(:failed) end, :infinity)
        end)
      catch
        :failed -> :failed
      end

    {:ready, 1, 0, 0} = :gen_server.call(pool, :status, :infinity)
    result
  end

  defp borrow(pool) do
    worker = :poolboy.checkout(pool, true, 0)
    :ok = :poolboy.checkin(pool, worker)
    :granted
  catch
    :exit, {:timeout, _} -> :timed_out
  end
end
