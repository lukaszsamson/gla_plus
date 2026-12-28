# Broadway batches and acknowledgements

This checks the callbacks and acknowledgement functions of Broadway
1.3.1. From the GLA+ root with test dependencies installed, pass an
unpacked copy of the package (the directory with `lib/broadway`).

```sh
MIX_ENV=test mix run campaigns/broadway/check.exs /path/to/broadway
```

With a copy in Hex's local cache one can prepare it with

```sh
mkdir -p _gla/broadway
tar -xOf ~/.hex/packages/hexpm/broadway-1.3.1.tar contents.tar.gz | tar -xz -C _gla/broadway
MIX_ENV=test mix run campaigns/broadway/check.exs _gla/broadway
```

## Batches and immediate acknowledgements

Each case in `check.exs` runs on the BEAM in a fresh task and in the model.
The script
compiles only the upstream modules it exercises. It calls
`Broadway.Topology.BatcherStage` directly, without a GenStage subscription
or a running pipeline.

- `size` fills a batch with two messages. Check their order and the
  trigger. `timeout` lets the timer of a partial batch fire.
- `flush` cancels consumers with a pending timer. `expired` handles
  cancellation with the timeout already in the mailbox. Both must
  deliver the partial batch once, drain the timer and leave nothing
  for a second cancellation.
- `partitions` sends messages 1, 2 and 3 under one key. The odd
  partition fills first. Cancellation flushes the remaining even
  partition. The dispatcher hash must route each batch to the partition
  in its metadata.
- `splitter` gives each key a separate budget of ten units. Messages
  costing four and six units fill the first key. A flush flag on the
  middle message of the second key must survive the final message in
  the same delivery. Both the order and the batch sizes are checked.
- `stale` takes a real timer message from the mailbox, then deliberately
  handles a delivery that closes the old batch and opens another under
  the same key. Passing the old timeout to the callback must leave the
  new batch intact. The driver imposes this callback order.
- `once` acknowledges two successful messages and one failed message
  immediately, then uses the returned messages for the final
  acknowledgement. A counting acknowledger checks the order, grouping
  and number of callbacks. `twice` deliberately reuses the originals
  instead. The extra acknowledgement must be seen on the BEAM and
  refute the model's law. This is misuse by the client.
- `caller` uses Broadway's own caller acknowledger. The callback
  invoked by `Enum.each/2` sends the successful and failed messages
  to the caller. Check that the caller receives one acknowledgement
  and no duplicate.

The model uses a quiet clock. It runs the function inside a telemetry
span without publishing the events and skips setting a process label.
The real run uses the installed telemetry library. No claim is made
about pipeline shutdown, demand or redelivery after worker failure.

## Worker death during shutdown

Run the separate failure campaign with the same unpacked source.

```sh
MIX_ENV=test mix run campaigns/broadway/failures.exs _gla/broadway
```

A single processor handles one job without batching. The handler sends
an effect marker, then returns the message. Broadway calls the campaign's
acknowledger with that successful message. It pauses before sending a
receipt and again before returning. Shutdown begins at the first pause.
Each observed pair records an effect's attempt number and whether the
driver received its receipt. Both come from the worker. Checking the
mailbox after its monitor fires avoids guessing how long a receipt takes.

| Case | Action during shutdown | Expected observations |
| --- | --- | --- |
| `drain` | Allow the acknowledger to send and return | `[{1, :acked}]` |
| `drop` | Kill before the send, no retry | `[{1, :unacked}]` |
| `retry` | Kill before the send, redeliver once | `[{1, :unacked}, {2, :acked}]` |
| `after_ack` | Kill after the send but before return, retry only without a receipt | `[{1, :acked}]` |
| `race` | Release the acknowledger and immediately signal kill, same retry policy | Both `retry` and `after_ack` outcomes |

The model must pass exhaustively with exactly the listed outcomes and
clean up workers, monitors, timers and messages. Two deliberately stronger
claims must fail. In `drop`, shutdown can complete without a receipt.
In `retry`, a single receipt can accompany two effects for the same job.
The driver decides whether to redeliver and starts a fresh worker or
pipeline for the second attempt. These counterexamples concern the
client's delivery policy. Broadway's terminator accepts either a final
stage's completion message or its death.

The script compiles the unpacked Broadway library and compares the model
with two BEAM controls.

* The model and one BEAM control call upstream `ProcessorStage`,
  `Acknowledger`, `Terminator` and `Subscriber` callbacks directly.
  The driver receives the first-stage shutdown notice, supplies no
  producers and triggers the final cancellation callback after processing.
  A draining worker stays alive until the terminator finishes. The model
  uses a quiet clock, skips process labels and runs telemetry span bodies
  without publishing events. It has at most four spawned processes.
* A second BEAM control uses `Broadway.start_link/2`, `push_messages/2`
  and `stop/1` with a GenStage producer. It waits for the producer's
  `prepare_for_draining/1` and the terminator's monitor of the original
  processor. It checks shutdown of the terminator and pipeline as well
  as the processor's exit reason. This excludes a replacement racing
  with lookup of the processor's registered name.

The four forced cases require exact agreement. Each live `race`
samples one schedule and must land in the model's set. The forced
cases independently exercise both outcomes on the BEAM.

The model omits the GenStage subscription protocol, supervision tree and
shutdown deadlines. A local message represents the effect and another
represents the receipt. No broker, durable commit, deduplication or
automatic redelivery guarantee is tested.
