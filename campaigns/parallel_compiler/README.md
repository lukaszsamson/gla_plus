# Waiting for a definition later in a file

Run from the root of GLA+ on Elixir 1.20.5 and OTP 28.

```sh
mix run campaigns/parallel_compiler/model.exs
for case_name in later hard soft chain missing; do
  elixir campaigns/parallel_compiler/beam.exs "$case_name" || exit 1
done
```

The two runners share the file descriptions in `files.ex`. The BEAM runner
writes actual Elixir files and compiles them in a fresh VM for each case.
The model uses the installed `Kernel.ParallelCompiler` coordinator and
`Kernel.ErrorHandler` wait protocol. The stand-ins from
`../stdlib_spike/parallel_compiler` replace file compilation, code loading,
checking, diagnostic formatting and some runtime calls. A simulated file reports
each module separately and waits for its acknowledgement.

| Case | Dependency | Required outcome |
| --- | --- | --- |
| later | B needs C, the second definition after A | A, B and C compiled |
| hard | A needs B before the file can define C, and B needs C | Compilation returns errors |
| soft | A can proceed if B is unavailable | A, B and C compiled |
| chain | Three files, A needs B and B needs C, two slots | A, B and C compiled |
| missing | A needs a module no file defines | Compilation returns errors |

Both failure cases require at least one error, with a source and error
severity. The installed compiler runs its own `print_error/5` and
`to_error/4`. The model replaces CLI formatting, converts its fixed binary
by identity and suppresses output. The file stand-in exits on an unresolved
hard dependency. The checks do not compare exception details or require a
specific diagnostic message. They also check for leftover processes and
timers. Pass case names to the model runner to restrict the run.

## Parallel verification

```sh
mix run campaigns/parallel_compiler/verify.exs
elixir campaigns/parallel_compiler/verify_beam.exs
```

The first check compiles one file and requires its `@after_verify` callback
to have run exactly once by the time compilation returns. The BEAM example
compiles an actual file. The next two checks give the installed
`Module.ParallelChecker` two empty module descriptions and one or two
slots. Each callback sends start and finish messages. Both must finish once
and their observed overlap must stay within the slot count. The model
also checks for stray messages, processes and timers. The last check is a
negative control. The same two-slot run must refute the one-slot limit.
The script exits successfully only if the expected property fails there.

The installed checker initializes its ETS table, registers modules, schedules
workers, collects their results and shuts down. Its `:proc_lib.start_link/3`,
`:proc_lib.init_ack/1` and `:gen_server.enter_loop/3` calls use a GenServer
adapter. It forwards the acknowledgement from the checker's own init and
delegates calls, casts and messages to the checker. This leaves startup
failures outside the check. The model supplies compiler options, disables
signature inference and returns no type or behaviour warnings for the
empty modules. This exercises scheduling with a quiet clock, without
checking type inference, runtime files, or long-verification notifications.

## Tagged monitor needed for loading

```sh
elixir -r campaigns/parallel_compiler/tagged_monitor.ex -e ':loaded = Campaign.TaggedMonitor.run()'
mix gla.check campaigns/parallel_compiler/tagged_monitor.exs --exhaustive
```

This isolates the `:erlang.spawn_opt/2` option used by
`Kernel.ParallelCompiler.load_module/3`. The monitor delivers a
`{{:module_loaded, ModA}, ref, :process, pid, :normal}` message. GLA+
has had the option since step 191, and the check passes. The spike's
`to_path` scenario still approximates it with a send before exit, so it
cannot establish the order of the loader's death and the notification.

## Loading a module while compiling to disk

```sh
mix run campaigns/parallel_compiler/loading.exs
for case_name in unused consumer producer two failed; do
  elixir campaigns/parallel_compiler/loading_beam.exs "$case_name" || exit 1
done
```

The standalone BEAM script runs real files in a fresh VM. In `failed`,
the defining module's `@on_load` returns `:oops`. A second file calls
`Code.ensure_compiled!(ModA)`. The call returns `ModA` even though
`:code.is_loaded(ModA)` immediately returns `false`. Compilation succeeds.
Afterwards `Code.ensure_compiled(ModA)` returns `{:error, :on_load_failure}`.
Run `consumer` for the same order with `:ok` from the hook. The other
cases put the definition first, supply two consumers, or compile the
definition alone. In the last case the compiler writes the BEAM file
without loading the module.

The model runs the installed compiler's `load_module/3` and the error
handler on Elixir 1.20.5. The loader calls `:code.load_binary/3` but
does not forward its return value. The error handler interprets the
loader's DOWN as `:found`, and the coordinator records the module as
loaded on a tagged DOWN. A failed load thus releases a waiter. The
`failed` case requires a counterexample to the property that a consumer
which got `:found` sees the module loaded.

The model inherits file compilation, path and checker stand-ins from
the spike. An ETS entry represents a successfully installed module.
The stand-in for the code server either inserts it once or returns the
load error. The installed compiler starts the loader with a tagged
monitor in the same step. The notification comes from the loader's
exit. Only the BEAM script executes the hook itself.
