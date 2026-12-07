# A server that writes two rows in one callback, and a process that kills
# it (test/step108_crash_points_test.exs). The table has an heir, which
# reads what the server left.
defmodule Fix.CrashPoints do
  use GenServer

  @table :crash_points

  # `heir` is given the table when the server ends. `pause`: on a real
  # node, a process that is told when the server is between its two
  # writes (the server then waits there); nil in a model.
  def init({heir, pause}) do
    Process.put(:pause, pause)
    @table = :ets.new(@table, [:named_table, :set, {:heir, heir, nil}])
    {:ok, 0}
  end

  # (a server answers when its init/1 is done: the table is there)
  def handle_call(:ready, _from, n), do: {:reply, :ok, n}

  # two rows that belong together, written one after the other
  def handle_cast(:pair, n) do
    true = :ets.insert(@table, {:a, n + 1})
    between()
    true = :ets.insert(@table, {:b, n + 1})
    {:noreply, n + 1}
  end

  # two requests to a store, each of which writes a row and its index
  def handle_cast(:requests, n) do
    :ok = Fix.CrashPoints.Store.put(@table, :a, n + 1)
    between()
    :ok = Fix.CrashPoints.Store.put(@table, :b, n + 1)
    {:noreply, n + 1}
  end

  # the two rows written by one closure
  def handle_cast(:closure, n) do
    Enum.each([:a, :b], fn key -> true = :ets.insert(@table, {key, n + 1}) end)
    {:noreply, n + 1}
  end

  # the two rows written in the protected part of one try
  def handle_cast(:in_try, n) do
    try do
      true = :ets.insert(@table, {:a, n + 1})
      true = :ets.insert(@table, {:b, n + 1})
    rescue
      _ -> :ok
    end

    {:noreply, n + 1}
  end

  defp between do
    case Process.get(:pause) do
      nil ->
        :ok

      pid ->
        send(pid, {:between, self()})
        receive do: (:never -> :ok)
    end
  end

  ## clients

  # asks for the write and kills the server, at any moment after
  def killer(server, what) do
    :ok = GenServer.call(server, :ready)
    GenServer.cast(server, what)
    Process.exit(server, :kill)
    :killed
  end

  # the same after a sleep: under `clock: :quiet` the server has done
  # everything it can do before the sleep ends
  def late_killer(server, what) do
    :ok = GenServer.call(server, :ready)
    GenServer.cast(server, what)
    Process.sleep(100)
    Process.exit(server, :kill)
    :killed
  end

  # The heir: what the server left, {a, b, index of a, index of b} (nil
  # for a row that is not there).
  def heir do
    receive do
      {:"ETS-TRANSFER", @table, _from, _data} -> read()
    end
  end

  def read do
    {value(:a), value(:b), value({:index, :a}), value({:index, :b})}
  end

  defp value(key) do
    case :ets.lookup(@table, key) do
      [{^key, value}] -> value
      [] -> nil
    end
  end

  # a process of another node that does nothing with the others
  def bystander, do: :ok
end

# What a server that owns the table does for one request: the row and
# its index.
defmodule Fix.CrashPoints.Store do
  def put(table, key, value) do
    true = :ets.insert(table, {key, value})
    true = :ets.insert(table, {{:index, key}, value})
    :ok
  end
end

defmodule Fix.CrashPointsProps do
  def left(view), do: Map.get(view.result, :heir)

  # the two rows are both there or both not
  def rows_together(view) do
    case left(view) do
      {:ok, {a, b, _ia, _ib}} -> a == b
      _ -> false
    end
  end

  # every row has its index and every index its row
  def no_torn_request(view) do
    case left(view) do
      {:ok, {a, b, ia, ib}} -> a == ia and b == ib
      _ -> false
    end
  end
end
