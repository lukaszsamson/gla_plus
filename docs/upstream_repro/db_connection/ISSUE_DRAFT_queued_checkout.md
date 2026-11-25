# Ownership: a checkout queued at the proxy is not served after the current client disconnects

<!-- DRAFT for elixir-ecto/db_connection. Not filed. -->

### Environment

* db_connection: master at `6599057` ("Reject checkouts after deadline (#357)")
* Elixir 1.21.0-dev, Erlang/OTP 28
* `pool: DBConnection.Ownership`, `ownership_mode: :manual`, one owner connection used by two allowed processes, default `queue_target` (50 ms) and `queue_interval` (1000 ms)

### Summary

Two processes share one owner's connection. The first holds it, the second is queued at the ownership proxy. If the first one's connection breaks (a callback returns `{:disconnect, ...}`), the proxy gives the connection back to the pool and stays alive, but it does not look at its queue. The queued request waits until the next queue poll drops it with "request was dropped from queue", although a request made after the disconnect gets a new connection at once.

The clause is in `Ownership.Proxy.pool_done/6`:

```elixir
if keep_alive? do
  {:noreply, %{state | holder: nil}}
```

After it the proxy's state is `%{holder: nil, client: <the client that disconnected>, queue: [<the waiting request>]}`. A new checkout request matches the `%{holder: nil}` clause of `handle_info/2` and checks a connection out of the pool. A queued one is only looked at by `next/1`, which runs on check-in, and by the poll.

### Expected behaviour

The queued request is served with a new connection, as a request arriving a moment later is.

If leaving the queue alone after a disconnect is deliberate, the second observation below still looks unintended: the proxy keeps the process that disconnected as its `client`.

### Actual behaviour

Output of the script below:

```
proxy after c1 disconnected: %{queue: {[], [{..., {c2, ref}}]}, client: c1, holder: nil}
c2 is in: {:current_function, {DBConnection.Holder, :checkout_call, 5}}
c1: :error
c2 (result, ms waited): {{:error,
  "could not checkout the connection owned by PID (:erlang). When using the sandbox, connections are shared, so this may imply another process is using a connection. Reason: connection not available and request was dropped from queue after 997ms. ..."},
 1004}
new request after the disconnect: {:fresh_request_got_a_connection, 0}
```

### Reproduction

Save as `queued_checkout_after_disconnect.exs` and run `elixir queued_checkout_after_disconnect.exs`, or `DB_CONNECTION_PATH=path/to/db_connection elixir ...` for a local checkout. It needs only db_connection. There is one 100 ms sleep, to let the second request reach the proxy before the first client disconnects.

<details>
<summary>queued_checkout_after_disconnect.exs</summary>

```elixir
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
```

</details>

### The proxy still counts the process that disconnected as its client

The same clause leaves `client` set. If the proxy shuts down later, `shutdown/2` takes the "it has a client" clause and reports that process as still using the connection, with whatever it is doing at that moment as the location. `stale_client_after_disconnect.exs` (the same setup; c1 disconnects and then waits in an unrelated function, the owner checks the connection in):

```
proxy after c1 disconnected: %{client: :c1, holder: nil}
proxy stopped with:
PID (:erlang) checked in the connection owned by PID (:erlang)
...
Client PID (:erlang) is still using a connection from owner at location:

    stale_client_after_disconnect.exs:45: Repro.Elsewhere.wait/0

The connection itself was checked out by PID (:erlang) at location:

    stale_client_after_disconnect.exs:62: anonymous fn/2 in :elixir_compiler_1.__FILE__/1
```

c1 gave the connection back before that.

<details>
<summary>stale_client_after_disconnect.exs</summary>

```elixir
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
```

</details>

### Impact

Small. It needs a shared sandbox connection, a second process already waiting for it, and a connection error in the first. The waiting process then gets a queue timeout error up to `queue_interval` later, where a retry would succeed. The misleading shutdown message needs only the connection error.

### Possible change

When the proxy stays alive without a connection, forget the client and serve the head of the queue the way a first checkout is served. The body of the `%{holder: nil}` clause moves into a function so both places use it; the queue keeps its order and nothing is sent through the mailbox:

```diff
@@ -102,6 +102,10 @@
         {:db_connection, from, {:checkout, _caller, _now, _queue?}},
         %{holder: nil} = state
       ) do
+    pool_checkout(from, state)
+  end
+
+  defp pool_checkout(from, state) do
     %{pool: pool, pool_opts: pool_opts, owner: {_, owner_ref}, post_checkout: post_checkout} =
       state
 
@@ -284,7 +288,14 @@
           done.(pool_ref, err)
 
           if keep_alive? do
-            {:noreply, %{state | holder: nil}}
+            # The connection is gone and so is the client. A queued
+            # request gets a new connection.
+            state = %{state | holder: nil, client: nil}
+
+            case :queue.out(state.queue) do
+              {{:value, {_, from}}, queue} -> pool_checkout(from, %{state | queue: queue})
+              {:empty, _queue} -> {:noreply, state}
+            end
           else
             {:stop, {:shutdown, err}, state}
           end
```

With it the first script prints `c2: {:c2_got_a_connection, 103}` (the 100 ms are the script's own sleep) and the second prints `%{client: nil, holder: nil}` and a shutdown message without the "still using" part.

It serves the waiting request whatever its age, as `next/1` does after a check-in; requests that waited longer than the queue timeout are still only dropped by the poll.

### Notes

* Found by exploring the interleavings of the unmodified `Ownership.Proxy` and `Holder` with two clients (a model checker over the compiled modules, about 3,000 states); with the queue poll left out, the second client waits for ever. With the change above every explored order ends with the second client holding a usable connection (about 4,000 states). A bounded check of one small scenario, not a proof.
* `mix test.all` gives the same result with and without the change. (On my Elixir 1.21.0-dev two tests fail either way: `ConnectTest` "backoff after failed after_connect" and `ClientTest` "reconnect when client exits".)
