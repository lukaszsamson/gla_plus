# Thousand Island handler admission on the BEAM

Use the unmodified [upstream main snapshot](https://github.com/mtrudel/thousand_island/tree/e92101b5d22a32a3292407dccce4b923d6265da2)
at `e92101b5d22a32a3292407dccce4b923d6265da2`. From the GLA+ root with
the test dependencies already available, compile telemetry for the current
OTP release, then run the standalone script. It compiles the checkout's
`lib/**/*.ex` in memory. All connections use 127.0.0.1 and ephemeral ports.

```sh
export MIX_ENV=test MIX_BUILD_PATH="$PWD/_gla/island-admission-$(elixir -e 'IO.write(System.otp_release())')"
mix deps.compile telemetry
elixir -pa "$MIX_BUILD_PATH/lib/telemetry/ebin" campaigns/thousand_island/admission/check.exs /path/to/thousand_island
```

## Capacity and recovery

Each case starts a fresh listener with one acceptor and one handler slot.
The [server options](https://github.com/mtrudel/thousand_island/blob/e92101b5d22a32a3292407dccce4b923d6265da2/lib/thousand_island.ex#L130-L141)
allow the acceptor to retry a full supervisor before closing the socket.
A TCP connect alone cannot show where the client is waiting. A private OTP
trace session observes returns from `DynamicSupervisor.start_child/2` in
that acceptor. The handler counts actual `init/1` calls separately.

- `close` and `kill` require a failed start due to capacity while the first
  handler can still echo. The second client sends a byte before the first
  handler exits. Closing the first socket or killing its handler must let
  that same waiting client receive its echo. These cases allow up to 1,500
  retries at 10 ms intervals to accommodate scheduler delays.
- `reject` keeps the first connection open through the initial attempt and
  two retries. The second socket must close with one acceptor `spawn_error`
  and no handler error field. The first client must still get an echo.
  After it closes, a fresh client must succeed.
- `:ignore` and `{:stop, :refused}` each fail the first handler's
  initialization on an empty listener. Both must close that socket,
  include the reason in the event measurements and serve a fresh client.

Every case checks the successful handler pid against the server's connection
list, monitors its exit, and requires the original acceptor and zero active
handlers at the end. Tracing and supervisor inspection depend on this source
layout. These are individual TCP runs with bounded waits. They do not model
all schedules, multiple acceptors, TLS or HTTP.

## An ambiguous failure reason

Two additional cases record the pinned revision's behavior. The
[telemetry documentation](https://github.com/mtrudel/thousand_island/blob/e92101b5d22a32a3292407dccce4b923d6265da2/lib/thousand_island/telemetry.ex#L88-L103)
distinguishes handler startup failure from capacity exhaustion. A handler
returning `{:stop, :max_children}` on an empty listener produces exactly
the same supervisor result as a full listener. The
[retry loop](https://github.com/mtrudel/thousand_island/blob/e92101b5d22a32a3292407dccce4b923d6265da2/lib/thousand_island/connection.ex)
treats both as capacity pressure.

- A one-time `{:stop, :max_children}` causes a second initialization for
  the **same socket**. The client gets its echo without a `spawn_error`.
- In `exhaust`, three failed initializations of that socket produce a
  single `spawn_error` **without an error field**. The socket closes.
  A new client succeeds on the fourth initialization.

These last two checks reproduce a discrepancy with the documented
distinction. Revisit their expectations if upstream changes the behavior.
