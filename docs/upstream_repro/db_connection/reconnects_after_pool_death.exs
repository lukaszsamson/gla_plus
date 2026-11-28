# After the pool process dies, its connection processes can be started
# again and connect again before the pool's supervisor is shut down.
#
# Run with:  elixir reconnects_after_pool_death.exs
# To use a local checkout:  DB_CONNECTION_PATH=. elixir reconnects_after_pool_death.exs
#
# Seen on db_connection 6599057 ("Reject checkouts after deadline (#357)"):
#
#   connects before the pool died: 1
#   connects after the pool died:  3
#   exit reason of the first connection process: {:shutdown, :no_more_pool}
#   exit reasons of the later ones: %{{:shutdown, :no_more_pool} => 3}
#   pool supervisor: ended with :shutdown while the watcher was suspended
#   watcher alive afterwards: true
#   children of DBConnection.ConnectionPool.Supervisor afterwards: []
#
# The order of events is forced: the watcher, which shuts the pool's
# supervisor down when the pool is gone, is suspended while the pool is
# killed and resumed afterwards. Without that the window is as long as
# the watcher takes to be scheduled and to make its call.

dependency =
  case System.get_env("DB_CONNECTION_PATH") do
    nil -> {:db_connection, "~> 2.10"}
    path -> {:db_connection, path: path}
  end

# (skipped when db_connection is already on the code path, e.g. elixir -pa)
unless Code.ensure_loaded?(DBConnection), do: Mix.install([dependency])

Logger.configure(level: :critical)
{:ok, _} = Application.ensure_all_started(:telemetry)
{:ok, _} = Application.ensure_all_started(:db_connection)

defmodule Repro.Conn do
  @behaviour DBConnection
  # every connect is reported, and waits until the script has a monitor
  # on the connection process
  def connect(opts) do
    send(opts[:test], {:connect, self()})

    receive do
      :go -> {:ok, :state}
    end
  end

  def disconnect(_, _), do: :ok
  def checkout(s), do: {:ok, s}
  def ping(s), do: {:ok, s}
  def handle_status(_, s), do: {:idle, s}
  def handle_begin(_, s), do: {:ok, :ok, s}
  def handle_commit(_, s), do: {:ok, :ok, s}
  def handle_rollback(_, s), do: {:ok, :ok, s}
  def handle_prepare(q, _, s), do: {:ok, q, s}
  def handle_execute(q, _, _, s), do: {:ok, q, :ok, s}
  def handle_close(_, _, s), do: {:ok, :ok, s}
  def handle_declare(q, _, _, s), do: {:ok, q, :cursor, s}
  def handle_fetch(_, _, _, s), do: {:halt, :ok, s}
  def handle_deallocate(_, _, _, s), do: {:ok, :ok, s}
end

test = self()

# The pool is started by a process of its own, so that killing the pool
# does not take this script along.
starter =
  spawn(fn ->
    Process.flag(:trap_exit, true)
    {:ok, pool} = DBConnection.start_link(Repro.Conn, pool_size: 1, test: test)
    send(test, {:pool, pool})
    Process.sleep(:infinity)
  end)

# (start_link returns before the connection has connected)
pool = receive(do: ({:pool, pool} -> pool))

first =
  receive do
    {:connect, pid} ->
      send(pid, :go)
      pid
  end

# (the connection has given its holder to the pool once the pool answers)
_ = :sys.get_state(pool)

[{_, pool_sup, _, _}] = DynamicSupervisor.which_children(DBConnection.ConnectionPool.Supervisor)
sup_ref = Process.monitor(pool_sup)

watcher = Process.whereis(DBConnection.Watcher)
# (NO_SUSPEND=1: nothing is forced, to see what the scheduler does)
forced = System.get_env("NO_SUSPEND") == nil
if forced, do: true = :erlang.suspend_process(watcher)
first_ref = Process.monitor(first)
Process.exit(pool, :kill)

# The first connection is idle, with its holder given to the pool: it
# learns of the pool's death by the holder coming back, and then finds
# no pool to give it to.
first_reason = receive(do: ({:DOWN, ^first_ref, _, _, reason} -> reason))

collect = fn collect, connects, reasons ->
  receive do
    {:connect, pid} ->
      ref = Process.monitor(pid)
      send(pid, :go)
      collect.(collect, connects + 1, Map.put(reasons, ref, nil))

    {:DOWN, ref, _, _, reason} when is_map_key(reasons, ref) ->
      collect.(collect, connects, Map.put(reasons, ref, reason))

    {:DOWN, ^sup_ref, _, _, reason} ->
      {connects, Map.values(reasons), {:ended, reason}}
  after
    500 -> {connects, Map.values(reasons), :alive}
  end
end

{connects, reasons, sup} = collect.(collect, 0, %{})
if forced, do: true = :erlang.resume_process(watcher)
Process.sleep(100)

IO.puts("connects before the pool died: 1")
IO.puts("connects after the pool died:  #{connects}")
IO.puts("exit reason of the first connection process: #{inspect(first_reason)}")
IO.puts("exit reasons of the later ones: #{inspect(Enum.frequencies(reasons))}")

case sup do
  {:ended, reason} ->
    IO.puts(
      "pool supervisor: ended with #{inspect(reason)}" <>
        if(forced, do: " while the watcher was suspended", else: "")
    )

  :alive ->
    IO.puts("pool supervisor: alive until the watcher was resumed")
end

IO.puts("watcher alive afterwards: #{Process.alive?(watcher)}")

IO.puts(
  "children of DBConnection.ConnectionPool.Supervisor afterwards: " <>
    inspect(DynamicSupervisor.which_children(DBConnection.ConnectionPool.Supervisor))
)

Process.exit(starter, :kill)
