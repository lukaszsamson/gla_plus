# ExUnit admission and batching

Run each command from the root of GLA+ on Elixir 1.20.5 and OTP 28.
The BEAM examples start their own server and need fresh VMs.

```sh
mix gla.check campaigns/ex_unit/batch.exs --exhaustive
elixir -r campaigns/ex_unit/batch.ex -e 'true = Campaign.Batch.run() == Campaign.Batch.expected()'
mix gla.check campaigns/ex_unit/admission.exs --exhaustive
elixir campaigns/ex_unit/beam.exs
```

The first case loads modules concurrently with requests for one batch at a
time. It checks the ungrouped module, the pair in the same group, the end
of the async queue and the separate sync list, in order.

The second case exercises the installed `ExUnit.Runner` and `ExUnit.Server`
with three async modules, one sync module and two slots. Each job sends
start and stop messages. The observer checks that at most two jobs overlap,
that the sync job starts after the three async jobs finish, and that each
module runs once. The BEAM example uses real ExUnit cases.

In the model the runner still spawns and monitors workers and chooses
when to start more. A stand-in for `run_module/5` sends the two messages.
Clock readings, signals, VM flags, filters, formatters, event reporting,
statistics and suite callbacks are outside this check. It covers successful
jobs only. The batch case stubs just the clock and time conversion.
