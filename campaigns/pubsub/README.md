# Phoenix.PubSub local delivery

Run this standalone campaign from the GLA+ root with test dependencies
installed and an unpacked copy of Phoenix.PubSub 2.4.1. With the package
in Hex's local cache, run

```sh
mkdir -p _gla/pubsub
tar -xOf ~/.hex/packages/hexpm/phoenix_pubsub-2.4.1.tar contents.tar.gz | tar -xz -C _gla/pubsub
MIX_ENV=test mix run campaigns/pubsub/check.exs _gla/pubsub
```

The script compiles the upstream PubSub module and its supervisor.
The driver starts a single duplicate-key Registry with the default
dispatcher and the same metadata as the supervisor. Local delivery uses
no adapter. The model runs the installed Registry from source with
shared ETS and a quiet clock. Each case must pass exhaustively within
its bounds and produce exactly the outcomes checked on the BEAM.

* `duplicates` subscribes twice to one topic and once to another.
  One local broadcast delivers two copies. One unsubscribe clears
  both registrations and leaves the other topic active.
* `from` excludes each of two subscribers in turn. Both registrations
  for the excluded pid must be skipped, even when the caller supplied
  someone else's pid. Removing the caller's registrations still lets
  the peer receive the next broadcast.
* `death` kills a subscriber with two entries on a shared topic and one
  on a private topic. After the monitor fires, the driver waits until
  `Registry.keys/2` sees no keys for the dead pid. The partition takes the
  keys before removing the topic entries, so the driver also synchronizes
  with the partition's internal `:sync` call to let that handler finish.
  Both topic lookups must be clear of the dead pid. The surviving subscriber
  must receive the next broadcast exactly once.
* `inflight` races unsubscribe against local broadcast. A custom
  sender pauses before sending until the subscriber has returned from
  unsubscribe and checked that the topic is empty. The publisher sends
  a completion marker after broadcast returns, so the subscriber can
  count deliveries without a sleep. The BEAM controls force removal
  before dispatch (no delivery) and pause inside the sender before
  removal (one late delivery). The model explores both orders.

A negative control requires a counterexample to the claim that unsubscribe
prevents an in-flight delivery. A sender that already received an entry
can still use it. This illustrates a limit on client assumptions.

Tested on Elixir 1.20.5 / OTP 28. This exercise uses one Registry partition.
It leaves out supervision, distributed broadcasts and adapter behavior.
