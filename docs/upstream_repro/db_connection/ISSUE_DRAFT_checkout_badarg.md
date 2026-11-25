# Ownership: checkout raises `ArgumentError` from `:ets.update_element/3` when the proxy shuts down during the handover

<!-- DRAFT for elixir-ecto/db_connection. Not filed. -->

### Environment

* db_connection: master at `6599057` ("Reject checkouts after deadline (#357)")
* Elixir 1.21.0-dev, Erlang/OTP 28
* `pool: DBConnection.Ownership`, `ownership_mode: :manual`, one owner and one allowed process

### Summary

A process allowed on another process's connection can get a bare `ArgumentError` out of `DBConnection.run/3` (and anything built on it) if the ownership proxy shuts down between giving the holder table to that process and the process's first write to it.

`Holder.checkout_call/5` receives `{:"ETS-TRANSFER", holder, ...}` and then calls `:ets.update_element(holder, :conn, ...)`. If the proxy has meanwhile handled the owner's `:DOWN`, it has deleted the holder (`Holder.delete/1`; the table is public, so the proxy can delete it although it no longer owns it), and the update raises.

The lookup a few lines later, in `checkout_result/4`, is already protected against the same situation:

```elixir
try do
  :ets.lookup(holder, :conn)
rescue
  ArgumentError ->
    # Deadline could hit and be handled by the pool before using the connection.
    {:error, checkout_deadline_error()}
```

The `update_element` before it is not.

### Expected behaviour

The checkout fails the way it does when the proxy goes away a moment earlier or later: a `DBConnection.ConnectionError` or an exit that names the checkout.

### Actual behaviour

Output of the script below (three runs out of three; the order of events is forced, there are no sleeps):

```
client: {:error, :badarg,
 [
   {:ets, :update_element, [#Reference<...>, :conn, [{6, #Reference<...>}, {7, #Reference<...>}]]},
   {DBConnection.Holder, :checkout_call, 5},
   {DBConnection.Holder, :checkout, 3}
 ]}
```

### Reproduction

Save as `checkout_badarg_when_owner_exits.exs` and run `elixir checkout_badarg_when_owner_exits.exs`, or `DB_CONNECTION_PATH=path/to/db_connection elixir ...` for a local checkout. It needs only db_connection. The order is forced with `:erlang.suspend_process/1`:

1. the proxy is suspended; the client sends its checkout request and waits in `checkout_call/5`; the client is suspended;
2. the proxy is resumed and gives the holder to the client;
3. the owner exits; the proxy shuts down and deletes the holder;
4. the client is resumed and takes the transfer message.

<details>
<summary>checkout_badarg_when_owner_exits.exs</summary>

```elixir
# A client's checkout raises ArgumentError when the ownership proxy shuts
# down between handing the connection over and the client's first use.
#
# Run with:  elixir checkout_badarg_when_owner_exits.exs
# To use a local checkout:  DB_CONNECTION_PATH=. elixir checkout_badarg_when_owner_exits.exs
#
# The order of events is forced with :erlang.suspend_process/1; nothing
# else is changed. Seen on db_connection 6599057:
#
#   client: {:error, :badarg,
#            [{:ets, :update_element, [table, :conn, [...]]},
#             {DBConnection.Holder, :checkout_call, 5},
#             {DBConnection.Holder, :checkout, 3}]}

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

wait = fn fun ->
  Enum.reduce_while(1..2000, nil, fn _, _ ->
    if fun.(), do: {:halt, :ok}, else: (Process.sleep(1); {:cont, nil})
  end)
end

{:ok, pool} =
  DBConnection.start_link(Repro.Conn,
    pool: DBConnection.Ownership,
    pool_size: 1,
    ownership_mode: :manual
  )

test = self()

# the owner of the sandbox connection
owner =
  spawn(fn ->
    :ok = DBConnection.Ownership.ownership_checkout(pool, [])
    send(test, :owned)
    receive do: (:exit -> :ok)
  end)

receive do: (:owned -> :ok)

proxy =
  Enum.find(Process.list(), fn pid ->
    match?({:dictionary, d} when is_list(d), Process.info(pid, :dictionary)) and
      Process.info(pid, :dictionary) |> elem(1) |> Keyword.get(:"$initial_call") ==
        {DBConnection.Ownership.Proxy, :init, 1}
  end)

# a client allowed to use the owner's connection
client =
  spawn(fn ->
    receive do: (:go -> :ok)

    result =
      try do
        DBConnection.run(pool, fn _conn -> :got_a_connection end)
      catch
        kind, reason ->
          {kind, reason, for({m, f, a, _} <- Enum.take(__STACKTRACE__, 3), do: {m, f, a})}
      end

    send(test, {:client, result})
  end)

:ok = DBConnection.Ownership.ownership_allow(pool, owner, client, [])

# 1. the client asks while the proxy is held back, and waits for the answer
true = :erlang.suspend_process(proxy)
send(client, :go)
wait.(fn -> Process.info(client, :current_function) == {:current_function, {DBConnection.Holder, :checkout_call, 5}} end)
true = :erlang.suspend_process(client)

# 2. the proxy hands the connection (an ETS table) to the client ...
true = :erlang.resume_process(proxy)
wait.(fn -> match?(%{client: {^client, _, _}}, :sys.get_state(proxy)) end)

# 3. ... and then its owner exits: the proxy shuts down and deletes the table
ref = Process.monitor(proxy)
send(owner, :exit)
receive do: ({:DOWN, ^ref, _, _, _} -> :ok)

# 4. only now does the client take the transfer message
true = :erlang.resume_process(client)

receive do
  {:client, result} -> IO.inspect(result, label: "client")
after
  5000 -> IO.puts("client: no result")
end
```

</details>

### Where it can happen

Anything that makes the proxy shut down in that window: the owner exiting (shown here), the ownership timeout, `ownership_checkin` by the owner. The usual case would be a test process finishing while a process it allowed (a LiveView, a Task, a GenServer) is starting a query. That process fails either way; the difference is that it fails with an `ArgumentError` from `:ets` and not with an error that says what happened.

I have only shown it for `DBConnection.Ownership`. With `DBConnection.ConnectionPool` alone I have not found such an order: its deadline handler first compares the deadline stored in the holder (`Holder.handle_deadline/2`), and that is still `nil` until this very `update_element` has run. The proxy deletes the holder without such a check (`Holder.delete/1` in `pool_done/6`).

### Possible fix

Protecting the update the way the lookup is protected. With this change the script prints a `DBConnection.ConnectionError` three runs out of three:

```diff
@@ -316,12 +316,24 @@
       {:"ETS-TRANSFER", holder, pool, {^lock, ref, checkin_time}} ->
         Process.demonitor(lock, [:flush])
         {deadline, ops} = start_deadline(timeout, pool, ref, holder, start)
-        :ets.update_element(holder, :conn, [{conn(:lock) + 1, lock} | ops])
+        try do
+          :ets.update_element(holder, :conn, [{conn(:lock) + 1, lock} | ops])
+        rescue
+          ArgumentError ->
+            # The pool may have taken the holder back and deleted it already.
+            cancel_deadline(deadline)
 
-        pool_ref =
-          pool_ref(pool: pool, reference: ref, deadline: deadline, holder: holder, lock: lock)
+            {:error,
+             DBConnection.ConnectionError.exception(
+               "connection not available because the pool closed it during checkout"
+             )}
+        else
+          _ ->
+            pool_ref =
+              pool_ref(pool: pool, reference: ref, deadline: deadline, holder: holder, lock: lock)
 
-        checkout_result(holder, pool_ref, checkin_time, timeout)
+            checkout_result(holder, pool_ref, checkin_time, timeout)
+        end
 
       {^lock, reply} ->
         Process.demonitor(lock, [:flush])
```

The wording of the message is a placeholder. At this point the client only knows that the holder is gone, not why.

### Notes

* Found by exploring the interleavings of the unmodified `Ownership.Proxy` and `Holder` with one client and an owner that may exit at any point (a model checker over the compiled modules, about 650 states). With the change above the same exploration finds no order in which the client ends with `badarg` (about 1,300 states). That is a bounded check of one small scenario, not a proof.
* `mix test.all` gives the same result with and without the change. (On my Elixir 1.21.0-dev two tests fail either way: `ConnectTest` "backoff after failed after_connect" and `ClientTest` "reconnect when client exits".)
* Happy to send a PR with the change and a test.
