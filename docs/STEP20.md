# Step 20: calls whose target is known only when they run

| | In the model |
|---|---|
| `apply(Mod, Fun, [A, B])`, `Mod.fun(args)` with the module in a variable | as before: a choice among the scenario's modules that define the function |
| a function **name** in a variable (`apply(mod, fun, [x])`, `Mod:Fun(X)`) | a choice among the exported functions of that arity in the scenario's modules (in the one module, if it is written out) |
| `apply(Mod, Fun, Args)` with the arguments in a list that is a value | the same, chosen by module, name and the length of the list |
| `apply(Fun, Args)` | the closure is called with the elements of the list |
| `function_exported?(Mod, Fun, Arity)` with name and arity written out | known when compiling: for the module at hand, or for each module of the scenario the variable can hold |
| `catch Expr` (the old form, in Erlang code) | the `try` it stands for: a throw gives its value, an exit `{'EXIT', Reason}`, an error `{'EXIT', {Reason, []}}`; effects inside are allowed |
| `:erlang.iolist_to_binary/1`, `IO.iodata_to_binary/1` | for a string or a list of strings, nested as it likes; a byte in it stops the run as unsupported |
| `:erlang.orelse/2`, `andalso/2`, `send/3`, `garbage_collect/0,1` | translated (`garbage_collect` does nothing) |

A value that names no exported function of the scenario stops the run as
unsupported; it is not guessed. So does a call that could mean more than
64 functions: every candidate is compiled at the call, and a scenario
with many modules and a name held in a variable gets large.

`test/step30_dynamic_calls_test.exs` (17 cases) and three more in
`test/step27_frames_test.exs` (Erlang's `apply/3` and `catch`), compared
with the BEAM.

## Census

Infrastructure applications, environment stubbed (489 entry points in 129
modules):

| | Step 16 | Now |
|---|---|---|
| Entry points that translate | 60% | 66% |
| Whole modules | 34% | 40% |

The census counts `apply/3` as translated whatever the size of the
scenario; the limit of 64 candidates is not in the figure.

What blocks most now: binary matching (55 entry points), `byte_size/1`
(33), closures with effects handed to library functions (26), binary
construction beyond strings (16), `iolist_size/1` (14), `String`
functions (`replace/3` 13, `split/2` 11), `:sys.handle_system_msg/6`
(11). Projection with each group credited in full: bytes and `String`
75% of entry points and 51% of modules; `Process.info`, `:proc_lib`,
`:sys` and small helpers 83% and 64%.
