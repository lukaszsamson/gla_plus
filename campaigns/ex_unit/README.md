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

## Grouped execution, failure limits and interruption

```sh
mix gla.check campaigns/ex_unit/grouped.exs --exhaustive
mix gla.check campaigns/ex_unit/failures.exs --exhaustive
mix gla.check campaigns/ex_unit/interrupt.exs --exhaustive
mix run campaigns/ex_unit/controls.exs
elixir campaigns/ex_unit/grouped_beam.exs
for mode in one both second; do
  elixir campaigns/ex_unit/failures_beam.exs "$mode" || exit 1
done
elixir campaigns/ex_unit/interrupt_beam.exs
```

All three checks use the installed server and runner. They share the
admission scenario's replacements for the clock, VM settings, signal
registration, filtering and reporting, with the following changes.

**Groups.** A and B share a group. C is independent and D is synchronous.
The model records start and stop messages in place of module bodies. It
requires each job to finish once, A and B to stay separate and D to wait
for the async jobs. Coverage requires an overlap with C. The BEAM script
holds A and C until both real tests have entered.

**Failures.** Each module has one deliberately failing test. The model
runs the runner's module and test loops and the installed
`ExUnit.RunnerStats` failure counter. It supplies test metadata, replaces
`spawn_test/3` with a failed test result and records each test-finished
event. With `max_failures: 1`, one failure must be reported and D must
never run. With two slots, both A and B can reach their test bodies, or
B can reach the limit before A starts its test. Both outcomes must be
reachable. The BEAM cases use a formatter to count reports. They exercise
one slot, hold both tests until both have started, or hold A in setup
until B's failure is reported.

**Interruption.** The observer sends the runner's internal `:sigquit`
message while two module workers are blocked. The runner must stop the
workers, notify the formatter and stop event delivery before acknowledging
the request. No queued module may start. The model substitutes blocked
module bodies and event callbacks and omits the process dictionary
snapshot. The BEAM case uses a real formatter. Both stop the waiting
runner after acknowledgement. No OS signal is sent. The check covers
module workers only. The BEAM script explicitly releases the individual
test processes because the VM remains running.

The controls script checks the one-slot failure case and then requires
three counterexamples. It splits the group, raises the failure limit to
two and suppresses the quit notification in separate runs.

## Repeating a suite

```sh
mix gla.check campaigns/ex_unit/repeat.exs --exhaustive
mix gla.check campaigns/ex_unit/repeat_order.exs --exhaustive
elixir campaigns/ex_unit/repeat_beam.exs
```

With one slot and seed zero, A and C run independently, B has two
parameter sets in one group and D is synchronous. B is also supplied
as an additional module. The first check requires both rounds to run
each of the five jobs once, with the original group and parameters,
and to leave D until last.

The model uses the admission stubs, records invocations in place of
module bodies and passes the runner's saved lists back to
`ExUnit.Server.restore_modules/2` between rounds. The BEAM script runs
real tests through `ExUnit.run([JobB])` with `repeat_until_failure: 1`.

The second check also requires the same order. On Elixir 1.20.5 it
finds a counterexample. Both the ungrouped modules and B's parameters
run in reverse order on repeat. Elixir 1.21.0-rc.0 includes the fix
from [elixir-lang/elixir#15877](https://github.com/elixir-lang/elixir/pull/15877)
and passes both checks. This compares the two rounds with one slot.
With more slots the order in which the tests run can vary.
