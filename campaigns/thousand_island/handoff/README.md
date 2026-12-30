# Suspending during connection setup

This standalone BEAM check runs the unmodified Thousand Island `main` at
`e92101b5d22a32a3292407dccce4b923d6265da2`. It starts a single acceptor
and allows one connection handler. The handler's `init/1` is deliberately held
so `ThousandIsland.suspend/1` can run after the supervisor starts it and before
the acceptor transfers the accepted socket.

The control lets initialization finish before suspension. The connection keeps
working until its read timeout, and a connection after resume is accepted.

In the held case, suspension closes the accepted socket and stops the acceptor.
The handler remains alive with its initial `{nil, state}` and no read timer.
After resume, `ThousandIsland.info/1` reports one active connection and a new
client is rejected even though no usable socket exists. Stopping that idle
handler frees the slot and the next client can exchange data.

Run from the GLA+ root with the pinned upstream checkout as the argument.
Telemetry must be on the Elixir code path; compile it for the current OTP
release first.

```sh
export MIX_ENV=test MIX_BUILD_PATH="$PWD/_gla/island-handoff-$(elixir -e 'IO.write(System.otp_release())')"
mix deps.compile telemetry
elixir -pa "$MIX_BUILD_PATH/lib/telemetry/ebin" \
  campaigns/thousand_island/handoff/beam.exs /path/to/thousand_island
```

This passed on Elixir/OTP 1.19.7/27.3.4.21, 1.20.5/28.5.0.11 and
1.21.0-rc.0/29.2.1. It uses only loopback TCP. The delay in `init/1` forces the
window, so this is a reproducible lifecycle bug in the server under a slow
handler initializer. It does not show how often the window occurs in normal
traffic. This campaign does not run in the GLA+ test suite.
