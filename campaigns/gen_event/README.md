# Does a successful handler swap preserve supervision?

Run from the repository root with the usual test dependencies and JDK.

```sh
MIX_ENV=test mix run campaigns/gen_event/check.exs
```

A client installs a supervised handler and a second handler with a
different ID in one unnamed manager. Another process sends one
`:gen_event.sync_notify/2` while the client replaces the supervised
handler. After both requests complete, the client deletes the replacement
and the second handler, checks that the manager is empty and reads the
`:gen_event_EXIT` notifications. The second handler must have seen exactly
one event in every run.

The BEAM controls force each order with messages and also run the race
once without a barrier. GLA+ explores the race and must find exactly the
two expected outcomes for each case. Observations contain the swap reply,
the result of deleting the replacement and the ordered exit notifications.

- **Replace.** The old handler transfers its history through `terminate/2`.
  The history shows which generation handled the event. In either order
  the client sees the swap and then the replacement's normal exit.
- **Reject.** The new handler returns `{:error, history}` from `init/1`.
  The swap reports that error and the old handler stays removed. The
  client receives the swap notification even though no replacement exists.
- **Remove.** The old handler returns `:remove_handler` on the event.
  If that happens first, `swap_handler/3` passes `:error` to the new
  handler in place of the old history. The new handler accepts it and
  records `:missing`. The swap returns `:ok`, but there was no handler
  left to inherit supervision from. Deleting the replacement produces
  no exit notification. The script expects a counterexample to the
  assertion that deletion always notifies the client.
- **Supervise.** With `swap_sup_handler/3` the replacement is supervised
  by the caller in both orders, even when the old history is missing.

The manager and dispatch code come from the installed OTP `:gen_event`
and `:gen` modules. On OTP 28.5.0.11 the unmodified startup path reaches
unsupported `:proc_lib.start_link/5` in `gen.erl`. Two model-only stubs
start a linked process in `:gen_event.init_it/6` and acknowledge startup
via a message. The BEAM uses normal OTP startup. The checks cover
successful local startup with default options and stop observing after
handler cleanup. They leave out startup failures, manager shutdown,
supervisor death and multiple concurrent notifications.
