# Poolboy waiters during overflow

Tested with the default `master` branch of Poolboy at
`9212a8770edb149ee7ca0bca353855e215f7cba5`, Elixir 1.20.5 and OTP 28.
Run from the root of GLA+ with that checkout as the argument.

```sh
MIX_ENV=test mix run campaigns/poolboy/waiters/check.exs /path/to/poolboy
elixir campaigns/poolboy/waiters/beam.exs /path/to/poolboy
```

Both scripts compile the checkout's unmodified `src/poolboy.erl` and
`src/poolboy_sup.erl` with debug information and use the idle GenServer
worker from the Poolboy campaign. The pool has one regular worker and
allows one overflow loan. All requests and returns use public Poolboy
calls. Each borrower checks in only its own successful loans, once each.
A killed borrower leaves recovery to the pool.

## Bounded races

A holder takes both loans. It returns the first as another process tries
to borrow. That process is killed or uses a zero-time checkout. In the
latter case it stays alive until after the holder successfully borrows
again. The holder keeps the second loan throughout the retry, so losing
the first slot would block progress. A third checkout must find the pool
full. Returning both loans must leave the second worker as the only idle
worker, no waiters, zero overflow, no leftover monitors and no stray
messages.

Each model run must exhaust its bounds and reach a state with the
competing borrower queued. The timeout case must see both grant and
cancellation. The checks inspect the pinned revision's queue fields.
They use one node, a quiet clock, default local signal delivery and at
most one call timeout. The script also runs each race five times on
fresh BEAM pools, checking the result against the model and borrowing
the surviving worker again.

## Forced BEAM orders

Two independent holders take the two loans. A first waiter and a live
waiter queue behind them, in that order. The driver checks the pool's
monitors before suspending it with `:sys.suspend/1`. It arranges and
verifies the order of the real messages in the pool mailbox, then
resumes the pool. The removal is either the first waiter's death
notification or the cancellation sent by `checkout/3` on timeout.
When both holders are released together either worker may return first.

| Removal in the mailbox | Loan received by the live waiter |
| --- | --- |
| Before both returns | First return |
| Between returns | First return, reassigned after the expired grant |
| After both returns | Second return |
| No removal | Second return while the first waiter holds the first |

The timeout is 750 ms. The driver checks the actual order and fails if
it misses the requested schedule. It keeps the timed-out waiter alive
through the capacity checks. Once the live waiter is the sole borrower,
the other worker must have exited, the pool must monitor only the live
waiter and a fresh overflow checkout must succeed. Returning that loan
must retire the new worker. The live waiter's return must restore
`{:ready, 1, 0, 0}`, clear the pool's monitors and allow another checkout
of the survivor. Surviving borrowers also check for stray messages and
monitors before exiting.

All seven orders recovered. These cases exclude worker crashes, duplicate
checkins and callbacks that continue using a worker after its loan ends.
