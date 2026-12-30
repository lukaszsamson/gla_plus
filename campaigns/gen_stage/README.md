# GenStage cancellation with one outstanding demand

Run from the GLA+ root with the test dependencies installed.

```sh
MIX_ENV=test mix run campaigns/gen_stage/check.exs
```

A manual consumer requests one job from a producer with a buffer of one.
Once the producer has seen the demand, the consumer calls
`GenStage.cancel/2` and tells the driver when that call returns. The
driver then sends the producer a command to emit one job. Can the retiring
consumer receive it?

The producer receives cancellation from the consumer and the command
from the driver. With `async_signals: :all` the command can arrive first.
The producer then sends the job to the consumer before confirming
cancellation. Both of these messages have the same sender and recipient,
so their order holds. The driver counts jobs reported by the consumer
up to its `handle_cancel/3` callback. It also checks the producer's
buffer count with a call ordered after its own command.

| When the driver emits | `async_signals` | Required outcomes as `{delivered, buffered}` |
| --- | --- | --- |
| After the request returns | `false` (default), `true` | `{0, 1}` |
| After the request returns | `:all` | `{0, 1}` and `{1, 0}` |
| After the consumer confirms cancellation | `:all` | `{0, 1}` |

Each model check must exhaust its bounds and produce exactly the listed
outcomes. A negative control requires the claim that the request alone
ensures buffering to fail with `:all`. GenStage documents cancellation
as asynchronous.

The script runs the same stages on the BEAM. It checks a live race against
the two allowed outcomes and forces the endpoint orders separately by
emitting before requesting cancellation or after confirmation. On Elixir
1.20.5 / OTP 28 with GenStage 1.3.2, 250 additional live race samples
all buffered the job. The forced delivery control exercises the producer's
behavior when emission comes first. The live samples did not demonstrate
overtaking.

The campaign uses the installed GenStage, its default demand dispatcher
and a temporary subscription on one node. It uses `GenServer.stop/1` for
teardown after observations. It excludes stage failure and shutdown races.

## After cancellation

- [Demand recovery](recovery/README.md) shows a buffered job overtaken
  by a later one when a replacement asks for one event.
- [Delivery across a consumer swap](delivery/README.md) checks job
  identities across the old and new subscriptions, including a stale
  request and a deliberately duplicated input as controls.
