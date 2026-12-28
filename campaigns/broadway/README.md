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

Each case runs on the BEAM in a fresh task and in the model. The script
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
