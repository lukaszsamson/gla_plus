# Step 26: the `sys` protocol and `proc_lib:hibernate/3`

Six modules of the infrastructure set lacked only this group: cowboy's
loop handlers and hackney's stream process, which are plain receive loops
that hand system messages to `sys:handle_system_msg/6`.

## `sys`, from OTP's own source

No model of `sys` was written. `sys.erl` and `gen.erl` are translated from
OTP's own code, like the scenario's modules: `handle_system_msg/6`, the
suspended loop, the replies. They are available to every scenario.

The target was **cowboy's `cowboy_loop` (2.14.0), unmodified**, with a
handler module of the scenario and a client that talks to the loop with
plain messages and with system messages (`{system, {Pid, Tag}, Request}`,
answered with `{Tag, Reply}`):

| Scenario | Result, the same on the BEAM |
|---|---|
| a message, `suspend`, another message, `get_state`, `resume`, a read, `stop` | the state seen through `sys` while suspended is the one before the second message; after the resume it is handled; the handler's `terminate/3` gets `stop` and the final state |
| `sys` terminate while a message is on its way | the handler's `terminate/3` gets the reason |

Both passes are exhaustive.

## `proc_lib:hibernate(M, F, Args)`

The process goes on in `M:F(Args)` and nothing of its caller is left.
In the model the frame stack of the process is dropped at that call (the
frames of the new call stay). A loop that hibernates in every round
needs no stack: four rounds pass with `max_stack: 2`, and the `after` of
a `try` around the loop's start never runs, as on the BEAM.

That the process sleeps until a message arrives is not modelled; the
module, function and argument list have to be written out at the call.

`test/step35_sys_loop_test.exs` (3 cases).

## Not covered

- `sys:get_status/1` (it reads the whole process dictionary),
  `change_code`, the debug options.
- The client side of `sys` (`sys:suspend/1` and the others go through
  `gen:call` with a process alias): the scenario's client sends the
  system messages itself.
- `proc_lib:spawn_link/3`, `start_link/3` and `init_ack`: processes
  started during a run.
- The `'$gen_call'` branch of `cowboy_loop` (calls from its supervisor).

## Census

Infrastructure applications (489 entry points in 129 modules): **75% of
entry points, 53% of whole modules** (73% and 50% before). Of the 61
modules that are not whole, 34 lack exactly one group; the largest are
process information (4), then `:proc_lib` spawning, ETS, Registry / pg,
Task and dynamic calls (3 each).
