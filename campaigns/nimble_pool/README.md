# NimblePool checkout after a skip

Finch 0.21.0 uses NimblePool for HTTP/1 connections. These checks use
NimblePool 1.2.0 directly with a one-worker pool and a small callback
module. They exercise optional callbacks that Finch's HTTP/1 pool does
not use. They make no claim about Finch requests or sockets.

From the GLA+ root with test dependencies installed, run

```sh
MIX_ENV=test mix run campaigns/nimble_pool/check.exs
TRIALS=50 MIX_ENV=test mix run campaigns/nimble_pool/beam.exs
```

The first command checks the unmodified pool in GLA+. The second runs
fresh pools and live borrowers on the BEAM. Pass `queue` to the second
script to run just the queue cases. The scripts assert the observed
behavior, including the failures described below. An upstream fix should
change those results.

## An idle worker with a waiting caller

One borrower holds the only worker. Two more request it with an infinite
timeout. The holder waits for both `handle_enqueue/2` callbacks before
returning the worker. The pool processes one request at a time, so the
checkin cannot overtake the second enqueue.

| First waiting request | First result | Second request |
| --- | --- | --- |
| Accepted | Worker used | Served |
| Skipped by `handle_enqueue/2` | Rejected | Served |
| Skipped by `handle_checkout/4` | Rejected | Stuck |

In the last case, `maybe_checkout/5` replies to the first waiter and
removes its request. It leaves the worker available but does not advance
the queue. GLA+ finds a deadlock with the second borrower in
`NimblePool.checkout!/4`. On the BEAM the holder reads the pool state
after its own checkin. The worker is idle, the second borrower is alive,
and its queued request is still present. A later borrower can take the
worker immediately. Returning it wakes the older waiter.

The state read depends on the pool's internal representation. The
additional checkout is a BEAM-only recovery step after the observation.
The model stops at the deadlock.

## A queued command loses its wrapper

`handle_enqueue/2` can attach data to the command passed to
`handle_checkout/4`. A worker that wraps the command gets it back wrapped
on immediate checkout and unwrapped after queueing. The pool stores the
original command in `requests` before invoking `handle_enqueue/2`. It
uses the returned command for an immediate attempt, then reads the
original from `requests` when serving the queue.

The same callback and command shape are used for both paths. The
`Campaign.Borrower.wrapped/1` check passes for immediate checkout and
fails for the queued one. The second borrower completes in this case.

## Caller monitors after rejection

A live client catches the documented exception from a skipped checkout.
In 1.2.0 the skipped reply raises before the caller removes its monitor.
Three skipped calls leave three monitors and produce three DOWN messages
when the pool stops. This holds for both rejection callbacks. Three
successful checkouts leave none. The model checks one checkout with the
client kept alive and requires the corresponding monitor violation.

Both queue findings reproduced in 50 trials per case on OTP 27, 28 and 29.
On OTP 28 they also reproduced in 50 trials against
[upstream 7cc6c89](https://github.com/dashbitco/nimble_pool/blob/7cc6c890d99d62e4d583a55ec542fd9e3519057c/lib/nimble_pool.ex).
That revision removes the caller monitor on a skipped reply. The
monitor check there found zero remaining monitors.
