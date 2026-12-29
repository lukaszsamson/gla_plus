# GenStage delivery across a consumer swap

From the GLA+ root with the test dependencies installed, run

```sh
MIX_ENV=test mix run campaigns/gen_stage/delivery/check.exs
```

The driver waits until the producer has seen one unit of demand, retires
the original consumer, and starts a distinct consumer with a fresh
subscription after the original confirms cancellation. Both consumers
use manual demand and temporary subscriptions. Each records every job
ID received in `handle_events/3`, including repetitions, and sends the
complete list from `handle_cancel/3`. Deliveries and confirmation travel
from the same producer to the same consumer in order. The check requires
the combined history to be exactly `[:job_a, :job_b]`.

## What GenStage promises

GenStage 1.3.2 documents `cancel/3` as asynchronous. Its protocol identifies
demand by subscription tag. A producer must reject an unknown tag with a
cancellation. Undispatched events fit in this producer's two-slot buffer.
Events handed off to a consumer that crashes can be lost. See the protocol and
buffering sections of the installed `deps/gen_stage/lib/gen_stage.ex`.

The default `GenStage.DemandDispatcher` carries unfilled demand from a cancelled consumer into the next ask.
Buffering events also reduces this pending demand. See `cancel/2`, `ask/3`
and `dispatch/3` in `deps/gen_stage/lib/gen_stage/dispatchers/demand_dispatcher.ex`.
The driver records the
cumulative units passed to `handle_demand/2` at each external emission
and after the replacement finishes. A consumer ask can use existing work
without calling the producer again.

## Expected observations

| Scenario | Original | Buffered at swap | Replacement | Left | Demand at emissions → final |
| --- | --- | ---: | --- | ---: | --- |
| Emission reaches the producer first | A | 1 | B | 0 | 1 → 2 |
| Cancellation reaches the producer first | — | 2 | A, B | 0 | 1 → 1 |
| Demand recovery | — | 0 | A, B | 0 | 1, 2 → 2 |
| Stale ask control | — | 0 | A | 1 | 1, 1 → 1 |
| Duplicate input control | A | 1 | A | 0 | 1 → 2 |

In the race, the driver emits both jobs after the cancellation request
returns. Signals from different senders can arrive in either order with
`async_signals: :all`. The replacement asks twice. If only B was buffered,
the second ask reaches the producer. If both jobs were buffered, the two
asks drain them without another callback.

In recovery the swap happens before either job arrives. The replacement
sends an ask, an emission command for A, another ask and a command for B,
then cancels. All five messages have the same sender and recipient.
The first ask uses the original demand and the second creates fresh demand.
The stale control uses the retired tag on the second ask, leaving B
buffered. The duplicate control supplies A twice instead of A and B. It
preserves the successful split's delivery counts and buffer sizes but
violates the identity check. Neither control changes GenStage.

## Scope and results

The script checks 100 live BEAM races, forces each endpoint order separately,
and runs the other three cases on the BEAM. On Elixir 1.20.5 and OTP 28
all 100 live races buffered both jobs. The model explored both orders.
The race and demand recovery passed exhaustively within the configured
bounds (1,914 and 1,243 distinct states respectively). Both controls
produced counterexamples to `Delivery.Swap.once/1` with the expected
histories. An unrelated failure or incomplete search fails the script.

The checks use one node, a quiet clock, three spawned stages and a mailbox
bound of six. They cover orderly cancellation without crashes, partitions,
buffer overflow or durable retries. Delivery means reaching the consumer
callback. The campaign makes no general exactly-once processing guarantee.
