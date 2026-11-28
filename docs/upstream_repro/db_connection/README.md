# db_connection: two behaviours of the ownership proxy, and one of the pool's tree

Both were shown by a model of the checkout protocol (the unmodified
`DBConnection.Ownership.Proxy` and `DBConnection.Holder`, explored with a
model checker; `docs/STEP14.md`) and then reproduced on the library
itself. Both scripts were run against db_connection `6599057` ("Reject
checkouts after deadline (#357)"). They need nothing but db_connection:

    elixir <script>.exs
    DB_CONNECTION_PATH=path/to/db_connection elixir <script>.exs

Whether either is a bug is for the maintainers to say. What is
established is the behaviour.

## 1. A checkout raises `ArgumentError` when the proxy shuts down during the handover

`checkout_badarg_when_owner_exits.exs`. Deterministic: the order of events
is forced with `:erlang.suspend_process/1`.

1. A client allowed on the owner's connection asks the proxy for it.
2. The proxy gives the holder table to the client
   (`:ets.give_away/3`).
3. Before the client has taken the transfer message, the owner exits. The
   proxy shuts down and deletes the holder
   (`Holder.delete/1`: the table is public).
4. The client takes `{:"ETS-TRANSFER", holder, ...}` and calls
   `:ets.update_element(holder, :conn, ...)` in
   `Holder.checkout_call/5`. The table is gone.

Result in the client:

    {:error, :badarg,
     [{:ets, :update_element, [...]},
      {DBConnection.Holder, :checkout_call, 5},
      {DBConnection.Holder, :checkout, 3}]}

The lookup a few lines later (`checkout_result/4`) is inside a `try` with
the comment "Deadline could hit and be handled by the pool before using
the connection" and turns the same situation into
`{:error, %DBConnection.ConnectionError{}}`; the `update_element` before
it is not protected. Anything that makes the proxy shut down in that
window has the same effect: the owner exiting, the ownership timeout,
`Proxy.stop/2`.

In the model: one client, the owner exiting at any moment; 654 states,
6 seconds, invariant "no client exits with badarg".

## 2. A checkout queued at the proxy is not served after a disconnect

`queued_checkout_after_disconnect.exs`. Uses one 100 ms sleep to let the
second request reach the proxy.

1. Client c1 holds the owner's connection; client c2 asks for it and is
   queued by the proxy.
2. c1's connection breaks (a callback returns `{:disconnect, ...}`), so
   c1 hands the holder back with `:disconnect`.
3. The proxy handles it with `{:noreply, %{state | holder: nil}}`. Its
   state is now `%{holder: nil, client: c1, queue: [c2]}`.

c2 stays in the queue until the next queue poll drops it:

    c2: {:error, "... connection not available and request was dropped
                  from queue after 994ms ..."}        (1 s after asking)
    new request after the disconnect: got a connection at once

A request that arrives after the disconnect takes the proxy's
`%{holder: nil}` clause and gets a new connection; the one that was
already waiting does not.

In the model (queue poll stubbed out): the queued client waits forever,
reported as a deadlock; 3,037 states, 9 seconds.

## 3. The proxy reports a client that already disconnected

`stale_client_after_disconnect.exs`. After the disconnect of section 2 the
proxy's `client` is still the process that gave the connection back. When
the proxy shuts down later, its message says "Client ... is still using a
connection from owner at location:" followed by whatever that process is
doing at that moment.

## Issue drafts

`ISSUE_DRAFT_checkout_badarg.md` and `ISSUE_DRAFT_queued_checkout.md`
(sections 2 and 3 together), each with its script embedded and a candidate
change. Both changes were run three ways: in the model
(`test/step23_db_connection_test.exs`: no `badarg` end state in 1,294
states; the queued client served in every end state, 4,044 states), with
the scripts here (a `ConnectionError` in place of `badarg`; the queued
client served after 103 ms; no stale client in the shutdown message), and
with db_connection's own `mix test.all`, which gives the same result with
and without them.

The model's passes for these scenarios are marked not exhaustive:
`Holder.done/4` updates the holder and gives it away inside one `try`,
which is one step in the model.

## 3. Connections are started again after their pool has died

`reconnects_after_pool_death.exs`, draft in
`ISSUE_DRAFT_reconnects_after_pool_death.md`. Deterministic with the
watcher suspended while the pool is killed: the connection process stops
with `{:shutdown, :no_more_pool}`, its supervisor starts it again, and
it calls `connect/1` again, three times (the supervisor's restart
limit), for a pool that no longer exists. With nothing forced
(`NO_SUSPEND=1`) no reconnect showed in 20 runs out of 20: the watcher
usually shuts the supervisor down first. Nothing is left behind either
way.

In the model (`test/step43_db_tree_test.exs`, the pool's death, slow
suite): 42,178 states, two sets of exit reasons.
