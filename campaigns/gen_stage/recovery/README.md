# A buffered job waits behind outstanding demand

On GenStage 1.3.2 a replacement consumer can ask for one job and receive
nothing while job 1 sits in the producer's buffer. When job 2 becomes
available the consumer receives **2 before 1**. The producer remembers
and eventually fulfills every unit of demand it receives.

Run from the GLA+ root with the test dependencies installed.

```sh
MIX_ENV=test mix run campaigns/gen_stage/recovery/check.exs
MIX_ENV=test mix run campaigns/gen_stage/recovery/beam.exs
```

The first script compares three BEAM runs to exhaustive bounded checks.
The second is a BEAM-only reproduction with automatic demand. It can also
run with just GenStage on the code path, using
`elixir -pa /path/to/gen_stage/ebin campaigns/gen_stage/recovery/beam.exs`.

## Manual demand and successive resubscriptions

The first subscription asks for two jobs. The producer records that it
owes two and has no jobs ready yet. The consumer calls
`GenStage.sync_resubscribe/4` and waits for cancellation of the previous
tag. This middle subscription asks for nothing. The producer emits one
or both jobs, which enter the buffer. The consumer replaces the middle
subscription the same way, then asks on the newest tag.

Each observation is `{deliveries so far, buffered count, jobs still owed}`.
The delivery callback matches the current subscription. After each step
the consumer sends the producer a marker following the ask or emission.
The producer replies to the consumer after dispatch, so any deliveries
precede that reply. The driver then reads the buffer count. No sleep or
absence of a message after a timeout decides the result.

| Case | Initially buffered | Replacement's first ask | First observation | Remaining steps and observations |
| --- | --- | --- | --- | --- |
| `partial` | 1 | 1 | `{[], 1, 1}` | Emit 2 → `{[2], 1, 0}`. Ask 1 → `{[2, 1], 0, 0}` |
| `full` | 1, 2 | 1 | `{[1], 1, 0}` | Ask 1 → `{[1, 2], 0, 0}` |
| `both` | 1 | 2 | `{[1], 0, 1}` | Emit 2 → `{[1, 2], 0, 0}` |

The checks pin these observations to make changes visible. A negative
control requires a counterexample to draining job 1 on the first ask in
`partial`. The model uses the installed GenStage, default demand dispatcher,
one node, two spawned stages and a quiet clock. The driver uses
`GenServer.stop/1` for teardown.

## Automatic demand

Two separate consumers each ask for one job automatically, then cancel
and stop. The producer has recorded both requests. It emits job 1 while
there are no consumers. A third consumer subscribes, also with
`max_demand: 1`. Its initial ask reaches the producer before the driver
releases job 2. Automatic replenishment yields `[2, 1]`. If both jobs
were ready before the third subscription the same consumer sees `[1, 2]`.
This reproduces the effect without manual demand, unequal limits or
resubscription on the same process.

## Why this matters

GenStage's “Buffering events” documentation says that an event which
cannot be sent immediately will be sent the next time consumers ask.
Its `handle_demand/2` documentation also assigns responsibility for unmet
demand to the producer. These probes follow that rule. The observed delay
conflicts with the next-ask behavior and is reproducible with a single
replacement consumer. A later ask recovers the first job, so these runs
show delayed and reordered work without establishing permanent loss.

In the 1.3.2 source, `GenStage.DemandDispatcher.cancel/2` moves the
unfilled demand to its pending count. Buffering job 1 reduces that count
from two to one in `dispatch/3`. On the replacement's ask, `ask/3`
credits the consumer with one but subtracts the pending unit and returns
zero to GenStage. Consequently `take_from_buffer_or_handle_demand/2` has
zero jobs to pull from the buffer. The newly emitted job 2 goes directly
to the waiting consumer. The next ask drains job 1.

The automatic case reproduced in 25 trials per order on OTP 27, 28 and
29 with GenStage 1.3.2 and on OTP 28 with
[upstream 6591314](https://github.com/elixir-lang/gen_stage/tree/6591314f2f9c20bb237fda9b784442a8976bd34c).
The bounded checks ran on Elixir 1.20.5 / OTP 28. No disconnect,
overflow, stale tag, external broker or concurrent producer is involved.

[GenStage issue 311](https://github.com/elixir-lang/gen_stage/issues/311)
covered a related reconnect problem. Here only part of the owed work
has reached the buffer when demand resumes. The fully buffered control
still drains in order.
