# Worker replacement and a pending checkin

This standalone campaign compiles the original Poolboy source from the tip of
upstream `master`, `9212a8770edb149ee7ca0bca353855e215f7cba5`. The BEAM
script checks one regular and one overflow worker. The bounded check also
executes the real Poolboy modules, with no stubs. The pool has capacity one
and one overflow slot.

A checked-out worker can fail while a second borrower waits. The pool replaces
it, serves the waiter and restores both slots. Both exhaustive model checks
pass and the corresponding real BEAM cases pass.

A separate test orders two genuine messages in Poolboy's mailbox. The holder
checks in its worker once, then an independent process kills that worker. If
Poolboy receives `checkin` before `EXIT`, it grants the already dead PID to a
waiting caller. With the opposite order, it grants a live replacement. This
occurs for either a regular or an overflow worker on OTP 27, 28 and 29. The
pool subsequently recovers its capacity. A checkout returns a PID, and the
library does not promise that PID will stay alive, so this is a stale grant
hazard rather than a proven contract violation. It matters when the borrower
immediately uses the returned worker and expects that call to succeed.

Run from the GLA+ root with the upstream checkout path in `POOLBOY_SRC`.

```sh
export POOLBOY_SRC=/path/to/poolboy
elixir campaigns/poolboy/replacement/beam.exs
MIX_ENV=test mix run campaigns/poolboy/replacement/check.exs
```

The BEAM orders passed on Elixir/OTP 1.19.7/27.3.4.21,
1.20.5/28.5.0.11 and 1.21.0-rc.0/29.2.1. The model run used
Elixir 1.20.5/OTP 28.5.0.11. The script forces the mailbox orders with
`:sys.suspend/1`, which establishes reachability, not their frequency.
This campaign is outside the GLA+ test suite.
