# Finch's HTTP/1 pool (finch 0.21.0, Finch.HTTP1.Pool over NimblePool),
# unmodified. What talks to the network is replaced: the connection
# (Finch.HTTP1.Conn, which is Mint underneath), telemetry and the clock.
defmodule Fix.Finch.Conn do
  # Stands for Finch.HTTP1.Conn: a connection is its map, `mint` is nil
  # until it is connected.
  def connect(conn, _name), do: {:ok, %{conn | mint: :socket}}
  def transfer(conn, _pid), do: {:ok, conn}
  def open?(%{mint: nil}), do: false
  def open?(_conn), do: true
  def set_mode(conn, _mode), do: {:ok, conn}
  def discard(_conn, _message), do: :unknown
  def close(conn), do: %{conn | mint: nil}

  # The request. `:hold` as the accumulator: tell the process named there
  # and never come back (the client is killed while it has the
  # connection). Else answer.
  def request(conn, _req, {:hold, peer}, _fun, _name, _receive_timeout, _request_timeout, _idle) do
    send(peer, :holding)

    receive do
      :never -> {:ok, conn, :unreachable}
    end
  end

  def request(conn, req, acc, fun, _name, _receive_timeout, _request_timeout, _idle) do
    {:ok, conn, fun.({:status, 200}, [req | acc])}
  end
end

defmodule Fix.Finch.Stubs do
  def start(_event, _meta), do: 0
  def stop(_event, _start, _meta, _measurements), do: :ok
  def exception(_event, _start, _kind, _reason, _stack, _meta), do: :ok
  def event(_event, _measurements, _meta), do: :ok
  def monotonic_time, do: 0
  def monotonic_time(_unit), do: 0
end

defmodule Fix.Finch do
  @reg Fix.Finch.Reg
  @shp {:http, "example.test", 80}
  @opts %{conn_opts: [], conn_max_idle_time: :infinity, pool_max_idle_time: :infinity}

  # the registry Finch keeps its pools in, and one pool of one connection
  def boot(clients) do
    {:ok, _} = Registry.start_link(keys: :duplicate, name: @reg)
    {:ok, pool} = Finch.HTTP1.Pool.start_link({@shp, @reg, 1, @opts, :infinity, true, 1})
    for c <- clients, do: send(c, {:pool, pool})
    :booted
  end

  defp request(pool, acc) do
    Finch.HTTP1.Pool.request(pool, :get, acc, fn part, acc -> [part | acc] end, @reg, [])
  end

  defp in_use do
    {:ok, status} = Finch.HTTP1.PoolMetrics.get_pool_status(@reg, @shp, 1)
    {status.in_use_connections, status.available_connections}
  end

  def get do
    receive do
      {:pool, pool} -> request(pool, [])
    end
  end

  # makes a request and then looks at the pool's metrics
  def get_and_count do
    receive do
      {:pool, pool} ->
        r = request(pool, [])
        # (the checkin is a message to the pool: asked after a round trip)
        _ = :sys.get_state(pool)
        {r, in_use()}
    end
  end

  # takes the connection and never gives it back
  def hold(peer) do
    receive do
      {:pool, pool} -> request(pool, {:hold, peer})
    end
  end

  # waits until the other client has the connection, kills it, then makes
  # a request of its own and looks at the metrics
  def kill_then_get(holder) do
    receive do
      {:pool, pool} ->
        receive do
          :holding ->
            ref = Process.monitor(holder)
            Process.exit(holder, :kill)
            receive(do: ({:DOWN, ^ref, _, _, _} -> :ok))
            r = request(pool, [])
            _ = :sys.get_state(pool)
            {r, in_use()}
        end
    end
  end
end
