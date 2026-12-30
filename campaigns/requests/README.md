# GenServer request collections

Run `mix run campaigns/requests/check.exs` from the repository root.
Each case issues two labelled requests. The local server holds requests
until a call or cast releases them in reverse order or the server stops. The
BEAM run inspects the caller's mailbox after stopping the server. The
model keeps the client alive to check its mailbox and monitors.

- `wait` times out with `wait_response/3`, then retrieves both replies
  by label. Deleting the entries leaves an empty collection.
- `abandon` uses `receive_response/3` instead. Neither late reply arrives.
- `check` ignores an unrelated message and handles one reply with
  deletion disabled and the other with deletion enabled.
- `down` stops the server before release. Both requests get a labelled
  error, in either order.
- `missing` addresses one request to an unregistered local name.
  Handling its `:noproc` response must leave the live request intact.
  `receive_response/3` and `check_response/3` must recognize the empty
  collection afterwards.
- `partial` keeps the first request id after a server death and deletes
  the second. The retained id stays in the collection but cannot
  produce another response.
- `race` releases both replies by cast while the caller tries a
  zero-time receive. The model must reach both abandonment and receipt.
  A reply can arrive while OTP is removing monitors. Neither outcome
  may leave a reply or monitor behind.
- `leak` mistakes a wait timeout for abandonment. Both replies are
  left in the BEAM mailbox and the model must refute `no_stray_messages`.

The scenario includes `:gen_server` and `:gen` in `modules:` to follow
the installed OTP collection code. Nothing is stubbed. (Until step 217 the
guard of `:gen.timeout_value/1` stopped the check: it compares the timeout with
4294967295, outside TLC's integer range.) The cases use zero and infinity only.
`test/step217_big_literals_test.exs` has finite and absolute ones.

## What a caller that stops waiting has left

```sh
mix run campaigns/requests/leaves.exs
```

`Laws.resources_released/2` on the question and the waiting. Another process
has the server answer at any moment. 1,000 runs on the BEAM for each case:

- `call`: `GenServer.call/3` that times out, its exit caught. Nothing is left,
  in the model and on the BEAM. OTP 24 and later close the alias and look for
  the reply once more. A separate count of 5,000 calls answered after the
  timeout had no late reply on OTP 27, 28 and 29.
- `by_hand`: the same message without an alias, as before OTP 24. The late reply
  is left in every run. This is the control.
- `abandon`: `receive_response/3`, all requests or the rest after one reply.
  Nothing is left.
- `wait`: `wait_response/3` does not give the requests up: the monitors and
  aliases stay, as documented. A misuse, as in `leak`.

The process that has the server answer is started in the operation:
`allow: [:processes]`.
