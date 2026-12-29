defmodule Campaign.RanchSlot do
  # Continue the upstream connection supervisor just after the first
  # handshake. Our driver is the single acceptor waiting for its reply.
  def run(mode) do
    driver = self()
    stats = :counters.new(2, [])
    :ok = :counters.add(stats, 1, 1)
    sup = spawn(fn -> supervise(driver, stats) end)
    mon = Process.monitor(sup)

    child =
      receive do
        {:ready, pid} -> pid
      end

    child_mon = Process.monitor(child)
    send(child, mode)

    receive do
      ^sup -> :ok
    end

    send(sup, {:ranch_conns_sup, :active_connections, self(), :count})

    active =
      receive do
        {:count, n} -> n
      end

    terminated = :counters.get(stats, 2)
    if mode == :remove, do: send(child, :finish)

    receive do
      {:DOWN, ^child_mon, :process, ^child, :normal} -> :ok
    end

    Process.exit(sup, :kill)

    receive do
      {:DOWN, ^mon, :process, ^sup, :killed} -> :ok
    end

    {active, terminated}
  end

  defp supervise(driver, stats) do
    Process.flag(:trap_exit, true)
    sup = self()
    child = spawn_link(fn -> connection(sup) end)
    Process.put(child, :active)
    send(driver, {:ready, child})

    state =
      {:state, driver, :listener, 1, :worker, :brutal_kill, :ranch_tcp, __MODULE__, [], 5000, 1,
       stats, %{}, :logger}

    :ranch_conns_sup.system_continue(driver, [], {state, 1, 1, [driver]})
  end

  defp connection(sup) do
    receive do
      :close ->
        :ok

      :remove ->
        send(sup, {:remove_connection, :listener, self()})
        receive do: (:finish -> :ok)
    end
  end

  def observed(view), do: elem(view.result.driver, 1)
  def exited(view), do: view.result.driver == {:ok, {0, 1}}
end
