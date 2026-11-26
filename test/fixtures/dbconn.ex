# The checkout protocol of db_connection in the model: the real
# DBConnection.Ownership.Proxy and DBConnection.Holder, with a pool that
# hands out one connection, clients, and stubs for what lies outside.

# A pool with one connection, written with Holder's own pool API.
defmodule Fix.DbPool do
  use GenServer
  alias DBConnection.Holder

  def init(_), do: {:ok, %{ref: make_ref(), log: []}}

  def handle_info({:db_connection, from, {:checkout, _callers, _now, _queue?}}, st) do
    holder = Holder.new(self(), st.ref, Fix.DbConn, :connected, 0)
    true = Holder.handle_checkout(holder, from, st.ref, nil)
    {:noreply, %{st | log: st.log ++ [:checkout]}}
  end

  # the connection comes back: checked in, or to be disconnected
  def handle_info({:"ETS-TRANSFER", holder, _from, {msg, ref, _extra}}, %{ref: ref} = st) do
    :ets.delete(holder)
    {:noreply, %{st | log: st.log ++ [msg]}}
  end

  # inherited from a holder of the connection that died
  def handle_info({:"ETS-TRANSFER", holder, _from, ref}, %{ref: ref} = st) do
    :ets.delete(holder)
    {:noreply, %{st | log: st.log ++ [:inherited]}}
  end

  def handle_info(_other, st), do: {:noreply, st}
end

defmodule Fix.DbStubs do
  # telemetry is outside the scenario
  def telemetry(_event, _measurements, _metadata), do: :ok

  def monotonic_time, do: 0
  def monotonic_time(_unit), do: 0
  def inspect_pid(_pid), do: "a process"
  def pruned_stacktrace(_pid), do: []
  # the queue is not polled: a queued request waits until it is served
  def start_poll(_now, state), do: state
end

# What stands for a DBConnection.Connection process next to the real
# ConnectionPool: it connects when the pool tells it to (a holder table,
# given to the pool as a checkin) and again after a disconnect or a ping.
defmodule Fix.DbConnProc do
  use GenServer
  alias DBConnection.Holder

  def init(_), do: {:ok, nil}

  def handle_info({:connect, pool, tag}, _st) do
    Holder.update(pool, tag, Fix.DbConn, :connected)
    {:noreply, {pool, tag}}
  end

  def handle_cast(:reconnect, {pool, tag} = st) do
    Holder.update(pool, tag, Fix.DbConn, :connected)
    {:noreply, st}
  end
end

# Stubs for the surroundings of the real ConnectionPool.
defmodule Fix.DbPoolStubs do
  def register_as_pool(_mod), do: :ok

  # the supervisor of the connections: here one process of the scenario
  def start_supervised(tag, _mod, opts) do
    send(Keyword.fetch!(opts, :conn), {:connect, self(), tag})
    {:ok, make_ref()}
  end

  def stop_supervised(_ref), do: :ok

  # DBConnection.Connection.disconnect/3, stop/3, ping/2
  def reconnect({pid, _holder}, _err, _state), do: GenServer.cast(pid, :reconnect)
  def reconnect({pid, _holder}, _state), do: GenServer.cast(pid, :reconnect)

  def convert_time_unit(time, _from, _to), do: time

  # only the pool asks: a counter of its own is enough
  def unique_integer do
    n = Process.get(:gla_unique, 0)
    Process.put(:gla_unique, n + 1)
    n
  end

  def process_info(_pid, _item), do: nil
end

# A clock that the scenario moves: a public table that `own` creates. Before
# it exists the time is 0.
defmodule Fix.DbClock do
  def now do
    :ets.lookup_element(:gla_clock, :now, 2)
  rescue
    ArgumentError -> 0
  end

  def now(_unit), do: now()

  def start(peers) do
    :ets.new(:gla_clock, [:named_table, :public])
    :ets.insert(:gla_clock, {:now, 0})
    for p <- peers, do: send(p, :clock)
    :owner
  end

  def set(t), do: :ets.insert(:gla_clock, {:now, t})
end

defmodule Fix.DbClient do
  alias DBConnection.Holder

  # Checks the connection out, looks whether it is usable while it holds
  # it, and checks it in.
  def work(proxy, timeout) do
    case Holder.checkout(proxy, [self()], timeout: timeout) do
      {:ok, pool_ref, _mod, _checkin_time, _state} ->
        usable = Holder.status?(pool_ref, :ok)
        Holder.checkin(pool_ref)
        {:held, usable}

      {:error, _error} ->
        :refused
    end
  end

  # Checks out and disconnects (as after a connection error): the proxy
  # then drops its holder and takes a new connection for the next client.
  def break(proxy, timeout) do
    case Holder.checkout(proxy, [self()], timeout: timeout) do
      {:ok, pool_ref, _mod, _checkin_time, _state} ->
        Holder.disconnect(pool_ref, :broken)
        :disconnected

      {:error, _error} ->
        :refused
    end
  end

  # Checks out and dies while it holds the connection.
  def crash(proxy) do
    case Holder.checkout(proxy, [self()], timeout: :infinity) do
      {:ok, _pool_ref, _mod, _checkin_time, _state} -> exit(:client_crashed)
      {:error, _error} -> :refused
    end
  end

  # the owner of the proxy: it only has to stay alive
  def own, do: :owner

  # Holds the connection while the clock passes `time`, then lets `other`
  # ask for it and checks in.
  def hold_past(proxy, time, other) do
    receive do
      :clock -> :ok
    end

    case Holder.checkout(proxy, [self()], timeout: :infinity) do
      {:ok, pool_ref, _mod, _checkin_time, _state} ->
        Fix.DbClock.set(time + 1)
        send(other, :go)
        Holder.checkin(pool_ref)
        :held

      {:error, _error} ->
        :refused
    end
  end

  # With the scenario's clock: holds the connection until a timer of its
  # own says that `time` has passed, having told `other` to ask for it.
  def hold_until(pool, time, other) do
    case Holder.checkout(pool, [self()], timeout: :infinity) do
      {:ok, pool_ref, _mod, _checkin_time, _state} ->
        send(other, :go)
        Process.send_after(self(), :late, time)

        receive do
          :late -> :ok
        end

        Holder.checkin(pool_ref)
        :held

      {:error, _error} ->
        :refused
    end
  end

  # Asks for the connection with a deadline, once it is told to.
  def work_by(proxy, deadline) do
    receive do
      :go -> :ok
    end

    case Holder.checkout(proxy, [self()], timeout: :infinity, deadline: deadline) do
      {:ok, pool_ref, _mod, _checkin_time, _state} ->
        Holder.checkin(pool_ref)
        :held

      {:error, error} ->
        {:refused, error.message}
    end
  end
end
