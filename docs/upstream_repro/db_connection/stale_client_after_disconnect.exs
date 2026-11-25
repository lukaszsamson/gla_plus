# After a client gave its connection back with :disconnect, the ownership
# proxy still has it recorded as its client. When the proxy shuts down
# later, its message says that this process "is still using a connection".
#
# Run with:  elixir stale_client_after_disconnect.exs
# To use a local checkout:  DB_CONNECTION_PATH=. elixir stale_client_after_disconnect.exs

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
  def connect(_), do: {:ok, :state}
  def disconnect(_, _), do: :ok
  def checkout(s), do: {:ok, s}
  def ping(s), do: {:ok, s}
  # every status request reports a broken connection
  def handle_status(_, s) do
    if :persistent_term.get(:broken, false),
      do: {:disconnect, RuntimeError.exception("broken"), s},
      else: {:idle, s}
  end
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

defmodule Repro.Elsewhere do
  def wait, do: receive(do: (:never -> :ok))
end

{:ok, pool} =
  DBConnection.start_link(Repro.Conn,
    pool: DBConnection.Ownership,
    pool_size: 1,
    ownership_mode: :manual
  )

test = self()
:ok = DBConnection.Ownership.ownership_checkout(pool, [])

c1 =
  spawn(fn ->
    receive do: (:go -> :ok)

    DBConnection.run(pool, fn conn ->
      send(test, {:proxy, elem(conn.pool_ref, 1)})
      # a connection error: c1 gives the connection back with :disconnect
      :persistent_term.put(:broken, true)
      DBConnection.status(conn)
      :persistent_term.put(:broken, false)
    end)

    send(test, :c1_done_with_the_connection)
    # c1 lives on and does something unrelated
    Repro.Elsewhere.wait()
  end)

:ok = DBConnection.Ownership.ownership_allow(pool, self(), c1, [])
send(c1, :go)
proxy = receive do: ({:proxy, p} -> p)
receive do: (:c1_done_with_the_connection -> :ok)
Process.sleep(50)

IO.inspect(Map.take(:sys.get_state(proxy), [:client, :holder]) |> Map.update!(:client, &(&1 && elem(&1, 0) == c1 && :c1)),
  label: "proxy after c1 disconnected")

# the owner checks the connection in; the proxy shuts down
ref = Process.monitor(proxy)
:ok = DBConnection.Ownership.ownership_checkin(pool, [])

receive do
  {:DOWN, ^ref, _, _, {:shutdown, %{message: message}}} ->
    IO.puts("proxy stopped with:\n" <> String.replace(message, ~r{#PID<[^>]*>}, "PID"))

  {:DOWN, ^ref, _, _, other} ->
    IO.inspect(other, label: "proxy stopped with")
after
  5000 -> IO.puts("proxy did not stop")
end
