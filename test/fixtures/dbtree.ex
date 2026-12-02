# db_connection's pool under its real supervision tree. Nothing of the
# library is replaced here: the pool's supervisor is started through
# DBConnection.Watcher by a DynamicSupervisor, and it starts the
# connection process (a gen_statem) and starts it again when it dies.
defmodule Fix.DbTree do
  alias DBConnection.Holder

  # What DBConnection.App starts, without the two supervisors this
  # scenario has no use for (Task.Supervisor and the ownership one), then
  # one pool with one connection. The clients are told where the pool is.
  def boot(clients) do
    children = [
      Supervisor.child_spec(
        {DynamicSupervisor, name: DBConnection.ConnectionPool.Supervisor, strategy: :one_for_one},
        id: DBConnection.ConnectionPool.Supervisor
      ),
      DBConnection.Watcher
    ]

    {:ok, _} = Supervisor.start_link(children, strategy: :one_for_all)
    # (the options as DBConnection.child_spec/2 hands them over since 2.10)
    opts = %{__struct__: DBConnection.SensitiveData, data: [backoff_type: :exp]}
    {:ok, pool} = DBConnection.ConnectionPool.start_link({Fix.DbConn, opts})
    for c <- clients, do: send(c, {:pool, pool})
    :booted
  end

  # The same, with the pool not linked to the process that starts it, so
  # that the pool can die alone.
  def boot_unlinked(clients) do
    children = [
      Supervisor.child_spec(
        {DynamicSupervisor, name: DBConnection.ConnectionPool.Supervisor, strategy: :one_for_one},
        id: DBConnection.ConnectionPool.Supervisor
      ),
      DBConnection.Watcher
    ]

    {:ok, _} = Supervisor.start_link(children, strategy: :one_for_all)

    {:ok, pool} =
      GenServer.start(DBConnection.ConnectionPool, {Fix.DbConn, [backoff_type: :exp]})

    for c <- clients, do: send(c, {:pool, pool})
    :booted
  end

  # The pool dies. The watcher, which monitors it, takes the pool's
  # supervisor down, and with it the connection process.
  def pool_dies do
    receive do
      {:pool, pool} ->
        [{_, pool_sup, _, _}] =
          DynamicSupervisor.which_children(DBConnection.ConnectionPool.Supervisor)

        conn = connection()
        r1 = Process.monitor(pool_sup)
        r2 = Process.monitor(conn)
        Process.exit(pool, :kill)

        receive do
          {:DOWN, ^r1, _, _, why_sup} ->
            receive do
              {:DOWN, ^r2, _, _, why_conn} ->
                left = DynamicSupervisor.which_children(DBConnection.ConnectionPool.Supervisor)
                {why_sup, why_conn, left, is_pid(Process.whereis(DBConnection.Watcher))}
            end
        end
    end
  end

  # the connection process, found the way an operator would: through the tree
  def connection do
    [{_, pool_sup, _, _}] =
      DynamicSupervisor.which_children(DBConnection.ConnectionPool.Supervisor)

    [{_, conn, _, _}] = Supervisor.which_children(pool_sup)
    conn
  end

  def work do
    receive do
      {:pool, pool} -> Fix.DbClient.work(pool, :infinity)
    end
  end

  # The deadline of a checkout (db_connection #357), on the tree. The
  # scenario's clock is a table that boot_clock makes and a client moves.
  def boot_clock(clients) do
    :ets.new(:gla_clock, [:named_table, :public])
    :ets.insert(:gla_clock, {:now, 0})
    for c <- clients, do: send(c, :clock)
    boot(clients)
  end

  # holds the connection while the clock passes `time`, then lets `other` ask
  def hold_past(time, other) do
    receive do
      {:pool, pool} -> Fix.DbClient.hold_past(pool, time, other)
    end
  end

  # asks with a deadline that has passed by then
  def work_by(deadline) do
    receive do
      {:pool, pool} -> Fix.DbClient.work_by(pool, deadline)
    end
  end

  # checks out and disconnects, as after a connection error
  def break do
    receive do
      {:pool, pool} -> Fix.DbClient.break(pool, :infinity)
    end
  end

  # Checks the connection out and, while it holds it, kills the connection
  # process. What it holds is then of no use; the supervisor starts
  # another connection process.
  def kill_while_holding do
    receive do
      {:pool, pool} ->
        {:ok, pool_ref, _mod, _checkin_time, _state} =
          Holder.checkout(pool, [self()], timeout: :infinity)

        conn = connection()
        ref = Process.monitor(conn)
        Process.exit(conn, :kill)

        receive do
          {:DOWN, ^ref, _, _, reason} ->
            usable = Holder.status?(pool_ref, :ok)
            {reason, usable, Holder.checkin(pool_ref)}
        end
    end
  end

  # ... and then asks again: the replacement serves it
  def kill_then_work do
    receive do
      {:pool, pool} ->
        send(self(), {:pool, pool})
        first = kill_while_holding()
        {first, Fix.DbClient.work(pool, :infinity), connection_replaced?(first)}
    end
  end

  defp connection_replaced?(_), do: is_pid(connection())
end
