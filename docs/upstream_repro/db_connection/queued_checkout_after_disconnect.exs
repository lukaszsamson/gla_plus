# A checkout queued at an ownership proxy is not served after the client
# holding the connection disconnects; it is dropped by the next queue poll.
#
# Run with:  elixir queued_checkout_after_disconnect.exs
# To use a local checkout:  DB_CONNECTION_PATH=. elixir queued_checkout_after_disconnect.exs
#
# Seen on db_connection 6599057 ("Reject checkouts after deadline (#357)"):
#
#   proxy after c1 disconnected: %{client: c1, holder: nil, queue: [c2]}
#   c2: {:error, "... request was dropped from queue after 994ms ..."}  (about 1 s later)
#   new request after the disconnect: got a connection at once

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

queue_target = String.to_integer(System.get_env("QUEUE_TARGET", "50"))

{:ok, pool} =
  DBConnection.start_link(Repro.Conn,
    pool: DBConnection.Ownership,
    pool_size: 1,
    ownership_mode: :manual,
    queue_target: queue_target,
    queue_interval: 1000
  )

test = self()
:ok = DBConnection.Ownership.ownership_checkout(pool, [])

c1 =
  spawn(fn ->
    receive do: (:go -> :ok)

    r =
      DBConnection.run(pool, fn conn ->
        send(test, {:proxy, elem(conn.pool_ref, 1)}); send(test, :c1_holds)
        receive do: (:break -> :ok)
        # a connection error: the proxy drops this connection
        :persistent_term.put(:broken, true)
        r = DBConnection.status(conn)
        :persistent_term.put(:broken, false)
        r
      end)

    send(test, {:c1, r})
  end)

:ok = DBConnection.Ownership.ownership_allow(pool, self(), c1, [])
send(c1, :go)
proxy = receive do: ({:proxy, p} -> p)
receive do: (:c1_holds -> :ok)
IO.inspect(Map.take(:sys.get_state(proxy), [:client, :holder, :queue]) |> Map.update!(:client, &(&1 && elem(&1, 0))), label: "proxy while c1 holds")

c2 =
  spawn(fn ->
    receive do: (:go -> :ok)
    t = System.monotonic_time(:millisecond)
    send(test, :c2_asks)

    r =
      try do
        DBConnection.run(pool, fn _conn -> {:c2_got_a_connection, System.monotonic_time(:millisecond) - t} end, timeout: 60_000)
      rescue
        e -> {:error, Exception.message(e) |> String.replace(~r{#PID<[^>]*>}, "PID")}
      end

    send(test, {:c2, r, System.monotonic_time(:millisecond) - t})
  end)

:ok = DBConnection.Ownership.ownership_allow(pool, self(), c2, [])
send(c2, :go)
receive do: (:c2_asks -> :ok)
# let c2's request reach the proxy and be queued behind c1
Process.sleep(100)
IO.inspect(Process.info(c2, :current_function), label: "c2 is in")
send(c1, :break)
Process.sleep(50)
IO.inspect(Map.take(:sys.get_state(proxy), [:client, :holder, :queue]) |> Map.update!(:client, &(&1 && elem(&1, 0))), label: "proxy after c1 disconnected")
IO.inspect(Process.info(c2, :current_function), label: "c2 is in")

receive do: ({:c1, r} -> IO.inspect(r, label: "c1"))

receive do
  {:c2, r, ms} -> IO.inspect({r, ms}, label: "c2 (result, ms waited)")
after
  10_000 -> IO.puts("c2: still waiting after 10 s")
end

# a request made after the disconnect, for comparison
t = System.monotonic_time(:millisecond)
r = try do DBConnection.run(pool, fn _ -> :fresh_request_got_a_connection end) rescue e -> {:error, Exception.message(e) |> String.replace(~r{#PID<[^>]*>}, "PID")} end
IO.inspect({r, System.monotonic_time(:millisecond) - t}, label: "new request after the disconnect")
