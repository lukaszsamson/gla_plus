# GenServer request collections

Run `mix run campaigns/requests/check.exs` from the repository root.
Each case issues two labelled requests to a local server. It holds
both replies until a third call releases them in reverse order. The
BEAM run inspects the caller's mailbox after stopping the server. The
model keeps the client alive to check its mailbox and monitors.

- `wait` times out with `wait_response/3`, then retrieves both replies
  by label. Deleting the entries leaves an empty collection.
- `abandon` uses `receive_response/3` instead. Neither late reply arrives.
- `check` ignores an unrelated message and handles one reply with
  deletion disabled and the other with deletion enabled.
- `down` stops the server before release. Both requests get a labelled
  error, in either order.
- `leak` mistakes a wait timeout for abandonment. Both replies are
  left in the BEAM mailbox and the model must refute `no_stray_messages`.

The scenario includes `:gen_server` in `modules:` to follow the installed
OTP collection code through `:gen`. The guard in `:gen.timeout_value/1`
uses 4294967295, outside TLC's integer range. The only stub accepts
exactly the two timeouts used here, zero and infinity. This leaves
validation of other timeouts and absolute deadlines outside the check.
