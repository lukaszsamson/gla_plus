# Stubs

A stub replaces a function, for the model only, by one written in
Elixir. It is how a scenario gets past code the model does not have
(the wall clock, the network, a library that is not translated) and
how it cuts away code that is not the point of the check. A stub is
also a claim about the replaced function that the checker does not
verify, and it can hide behaviour: see [What a stub can cost](#what-a-stub-can-cost).

## When a stub is needed

A run that reaches a function the model neither translates nor knows
stops the check:

```
UNSUPPORTED  call to :telemetry.execute/3 at lib/my_app/worker.ex:14 (in MyApp.Worker.done/1)
```

The line names the function as it is called in the compiled code,
which is not always what the source says: `System.monotonic_time()`
is reported as `:erlang.monotonic_time/0`, because Elixir inlines it.
Stub the function the line names.

## The syntax

```elixir
stubs: %{
  {:telemetry, :execute, 3} => {MyStubs, :execute},
  {System, :system_time, 1} => {MyStubs, :system_time}
}
```

The key is the function replaced, `{module, name, arity}`; the value is
`{module, name}` of a function with the same arity. The stub module has
to be compiled for the scenario like the rest of its code: in `files:`
or in the project. Every replacement is listed in the result's
assumptions ("System.system_time/1 is replaced by the scenario's stub
MyStubs.system_time/1"). A key that names no function of its module (a
misspelt name, a wrong arity) would replace nothing, so the check
refuses it with an `ArgumentError`; a stub of a function that the
scenario's code does not call is allowed, and the assumptions name it under
"stubs that replace nothing".

```elixir
defmodule MyStubs do
  def execute(_event, _measurements, _metadata), do: :ok
  def system_time(:millisecond), do: GlaPlus.Model.choose([0, 1000])
end
```

A stub is translated like any other code, so it can do what that code
can: send, call, receive, raise. It can also leave a value to the
checker: `GlaPlus.Model.choose(options)` makes one run for each option.

Private functions can be replaced too: `{MyApp.Worker, :fresh_id, 0}`
replaces the private `fresh_id/0` wherever the module calls it
(`test/step12_stubs_test.exs` in the repository).

A stub applies to every call in the code that the model translates: to
callbacks, to the function a client starts in, and to calls whose module
or function is a value.

## A stub of a function that the library calls

`Enum.sort/1` calls `:lists.sort/1`. With a stub of `:lists.sort/1`, a
check uses it for both. The model normally has an operator of its own for
`Enum.sort/1`, which calls nothing. When the library's code for such a
function can reach a stubbed function, GLA+ translates that code instead of
using the operator. That takes more time and gives a longer trace,
and if the code has something the model cannot translate, the check
stops there as `UNSUPPORTED`. It does not go on without the stub.

Three things to know:

- The compiled code decides. Elixir computes `String.length("abc")`
  when it compiles and puts some functions into their callers, so there
  may be no call left to replace. This is the same on the BEAM.
- Processes, messages and tables are parts of the model: `GenServer.call/3`
  and the other functions of `GenServer`, `:gen_server` and `:gen_statem`,
  `:erpc`, `Task.async_stream`, `:ets` and the like have no
  code to translate. A stub that only their real code would reach is not
  used there, and the assumptions say so: "the stub of :erlang.monitor/2 is not
  used inside GenServer.call/2: the model has a part of its own for that".
- Logging and the text of an error message (`inspect/1` in it) are not
  looked into.

The text of a result (`mix gla.check`) has one line for each stub that is not
used in such a part, and for each stub that replaces nothing.

The same holds for a library module that the scenario brings itself, in
`ebin:` or `files:`: its code runs, also where the installed library calls it.
Another version of a part of the model (`GenServer`, `:pg`, `:global`,
or `Registry` without `registry: :source`) is refused.

## Logging, telemetry and the clock

What these do without a stub, with one client that makes the call and
returns:

| Call | Without a stub | Stub to write |
|---|---|---|
| `Logger.info/1`, `debug`, `warning`, `error` (the macros) | Skipped: the macro's "is this level enabled?" is answered no, so the message is not built, and the call returns `:ok`. The result lists "Logger calls are skipped". | none |
| `:logger.info/1` and the other level functions of `:logger` | Skipped: the call returns `:ok` (its arguments are computed as usual). Erlang's `?LOG_*` macros are answered "not allowed". | none |
| `Logger.metadata/1` | `UNSUPPORTED call to Logger.metadata/1` | `def metadata(_), do: :ok` |
| `:telemetry.execute/3` | `UNSUPPORTED call to :telemetry.execute/3` | `def execute(_, _, _), do: :ok` |
| `:telemetry.span/3` | `UNSUPPORTED call to :telemetry.span/3` | `def span(_event, _meta, fun), do: elem(fun.(), 0)` (runs the function, returns its result) |
| `System.monotonic_time/0,1` without `clock:` | `UNSUPPORTED call to :erlang.monotonic_time/0` (or `System.monotonic_time/1`) | a stub, or a `clock:` in the scenario |
| `System.monotonic_time/0,1` with `clock: :quiet` or `clock: true` | Reads the model's clock in milliseconds, which is also the native unit; 0 at the start. Two reads with no step between them give the same value. | none |
| `System.system_time/0,1`, `:os.system_time/1`, `DateTime.utc_now/0` | Unsupported, with any `clock:` | a stub; `System.system_time/0` is reported as `:erlang.system_time/0` |
| `IO.puts/1` | `UNSUPPORTED call to IO.puts/1` | `def puts(_), do: :ok` |

The stubs in the last column were run: each check then passes, with the
stub among the assumptions. A stub that drops a telemetry event or a
log line also drops whatever a handler attached to it would do; a
handler that sends a message or writes a table is behaviour the model
then does not have.

## What a stub can cost

A stub decides where the model's steps are. The checker interleaves
processes only between steps: a step is one process running until its
next send, receive, call or other effect that another process could
see. A stub that turns a call to another process into a call of a
function in the same process removes a step, and with it every
interleaving that would have come in between.

This was measured on a published issue
([phoenixframework/group#32](https://github.com/phoenixframework/group/issues/32);
`test/step104_group_published_issues_test.exs` in the repository). A
shard handles a peer's message with two requests to another process,
`Group.Replica.Data`; a shard killed between them leaves Data with the
first and not the second, and the shard started in its place never
sends the peer what it should. The scenarios of the earlier steps
stubbed `GenServer.call/3` to Data by calling `Data.handle_call/3` in
the shard itself (the shard owned the tables). A read or write of a
table by its owner is no step, so both requests, and everything up to the
shard's next send, were one step:

- With that stub, a search in which another process kills the shard at
  any moment passes. The kill cannot come between the two requests.
- With a stub that makes the answer of Data a step of its own, the
  same search fails the law, and the trace is the issue's: the shard
  has Data's answer to the first request and is dead.

The second stub is the first one followed by a step:

```elixir
def data_call_then_a_step(server, request, timeout) do
  reply = data_call(server, request, timeout)
  :answered = GlaPlus.Model.choose([:answered])
  reply
end
```

`GlaPlus.Model.choose/1` is an effect, so it ends a step even with one
option. Nothing in the passes of the earlier steps said that a kill
between two requests was not among the runs; the notes listed "a shard
that ends in the middle of a write" as not checked, and its weight was
not known until somebody else's finding fell in it.

So: when a stub replaces a call to another process, or a sequence of
operations another process could observe, ask whether something could
happen in between on the BEAM, and if it matters, put a step there.

## Timers: `timer_budgets`

A timer may fire at any moment, at most `max_timer_fires` times in a
run (by default 2). `timer_budgets` gives a timer its own budget:

```elixir
timer_budgets: %{idle: 0, "replica.ex:3599" => 0}
```

`:idle` is the timeout a callback returns; `"file.ex:LINE"` is a timer
started at that line (the base name of the file). `0` holds the timer:
it never fires. Holding a periodic timer (an anti-entropy turn, a
heartbeat) is a common way to keep a search finite. A timer held at 0
is an assumption of the scenario, listed in the result ("timers started
at replica.ex:3599 never fire"), and a pass can still be exhaustive. A
timer whose budget (`max_timer_fires`, or a budget above 0) is used up
while it can still fire makes a pass `not exhaustive`, and the result
says so: the runs in which it fires again were not explored.

## Choices: `GlaPlus.Model.choose/1`

```elixir
def get(_url), do: GlaPlus.Model.choose([{:ok, 200}, {:error, :timeout}])
```

The checker makes one successor for each option, so every option is
explored in every place the stub is called. A choice is a step. On the
BEAM, outside the checker, `choose/1` takes its values from the process
dictionary key `:gla_choices` (a list, taken from the front) and
raises without one.

On one node `mix gla.check --replay` requires a scenario without stubs.
With `nodes:` it can replay direct calls to these functions with stubs:

- `System` or `:erlang` clock readings (`system_time`, `monotonic_time`,
  `time_offset`)
- `Process` or `:erlang` timer operations (`send_after`, `cancel_timer`,
  `read_timer`), `:erlang.start_timer` and `Process.sleep/1`

The replacement must be exported by a module in `files:` or `modules:`;
otherwise no script is written ("cannot replay this scenario: the stub
... must be exported by a module of the scenario's files: or modules:").
The script rewrites direct calls in those modules as compiled, so stub
the function the compiled code calls. Elixir (1.19 to 1.21) compiles
`Process.cancel_timer/1,2`, `Process.read_timer/1` and the clock readings
without a unit (`System.system_time/0`, `System.monotonic_time/0`,
`System.time_offset/0`) to the `:erlang` function of the same name and
arguments. Stub that function. `Process.sleep/1` and the clock readings
with a unit stay calls of `Process` and `System`.

`Process.send_after/3` and `/4` differ between the versions. Elixir 1.19
compiles `Process.send_after(pid, message, delay)` to
`:erlang.send_after(delay, pid, message)`, and
`Process.send_after(pid, message, delay, opts)` to
`:erlang.send_after(delay, pid, message, opts)`: the time comes first.
Elixir 1.20 and 1.21 keep both as calls of `Process`, with the arguments
as written. To replay on all of them,
stub both calls and account for the different argument order.

Where a stub applies in the script follows the model. The model replaces
a stubbed function wherever the code it runs calls it: in the scenario's
modules, and in OTP's `supervisor`, which it runs from the source. So the
script replaces direct calls in the modules of `files:` and `modules:`
and in its private copy of the supervisor code for trees the scenario
starts (the timer of a child's `shutdown:`, the clock of the restart
intensity). `:erpc`, `GenServer.multi_call` and `:global` are parts of
the model itself, which reads no clock there: the script's copies of
those modules keep the real clock and timers, as do dynamic calls
(`apply/3`) and all other code. The script prints the stubs.
The script does not replace a call that the library makes: a stub of
`:erlang.send_after/3` is used inside `Process.send_after/3` by the model
and not by the script. Stub the function that your code calls.
A successful replay is evidence under those replacements. Replay can
also wait for a real `:erlang.start_timer/3` message sent to self within
two seconds, including the timer used by `GenServer.multi_call`. Other
virtual clock advances still prevent replay.
