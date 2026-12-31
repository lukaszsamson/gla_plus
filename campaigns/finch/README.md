# A Finch HTTP/1 waiter dies as the only slot comes free

Run from the root of GLA+ with the test dependencies installed.

```sh
MIX_ENV=test mix run campaigns/finch/beam.exs
MIX_ENV=test mix run campaigns/finch/check.exs
```

The holder checks out the sole slot and waits for a second request.
Both scripts check the actual queue for the waiter's pid, two outstanding
requests and Finch's counters (one in use, none available). In each case
the holder must then borrow the slot again. After that checkin the queue,
requests, monitors and holder's mailbox must be empty and the counters
must read zero in use and one available.

The model also checks `Laws.bounded_concurrency/2` at each step. It
counts NimblePool requests with a checked-out worker (`:state`) while
excluding a queued command (`:command`). Each scenario must reach a state
with one active loan. This checks the pool's record of admissions.
The final checks above also exercise the next checkout and read the
counters independently.

Observed with Finch 0.21.0 and NimblePool 1.2.0 on Elixir 1.20.5 and
OTP 28.5.0.11. All four checks were exhaustive within their bounds.

| When the waiter stops | Distinct states | Model observations | BEAM, ten trials each |
|---|---:|---|---|
| Finch cancels the queued asynchronous request | 416 | Cancelled | 10 cancelled |
| Killed before the holder returns its slot | 335 | Unserved | 10 unserved |
| Killed after its checkout callback starts | 361 | Served | 10 served |
| Killed immediately after the holder sends its checkin | 504 | Served or unserved | 10 unserved |

Served means the checkout callback signalled its entry before dying.
The last case races that signal with the kill. The negative control
requires a counterexample to the claim that the waiter can never enter
the callback in this race. The preceding case forces entry on the BEAM
by waiting for that signal before sending the kill.

## Scope

The pool runs Finch's own HTTP/1 callbacks, metrics and NimblePool.
Only the cancellation case uses `Finch.HTTP1.Pool.async_request/4` and
`cancel_async_request/1`. The other borrowers use `NimblePool.checkout!/4`
directly to signal entry or to return the fresh slot as closed. No
request reaches the transport. The campaign checks recovery of a lazy
pool, leaving reuse of open sockets, HTTP/2 and timeouts untested.

The BEAM trials use fresh holders with the same pool. Each model starts a
new pool. On the BEAM the holder polls the request count. In the model
it sleeps for one quiet tick before checking the same queue. Clock reads
and the telemetry start time return zero. The limits are four spawns
(registry, partition, pool, waiter), five messages per mailbox, stack
depth 40 and maximum integer 20,000.
