# Step 30: review round 6

Two reviews of `d37a551..70ab8ae` (steps 22 to 29). Every finding was
first written as a program and run on the BEAM and in the model
(`test/fixtures/review6.ex`); the table says what came out. Tests:
`test/step41_review6_test.exs` (19 cases, each compared with the BEAM).

## Findings

| Finding (who) | Before | Now |
|---|---|---|
| `GenServer.start_link(M, a, name: nil)` registered the atom `nil` (Gemini) | the second such start: `{:error, {:already_started, _}}` | no name, as on the BEAM |
| `Process.register(pid, nil)` returned `true` (Gemini) | `true` | `FunctionClauseError`, from Elixir's own guard (`GlaPlus.Prelude.register/2`) |
| a server the scenario names could register a second name (Gemini) | allowed | `badarg` |
| a process started with `spawn` that waits in a receive for ever, clients done: `Deadlock` (Gemini) | false deadlock | quiet, like an idle server. A client that waits is still a deadlock |
| `demonitor(ref)` by a process that does not own the monitor removed it (GPT) | the owner never got `DOWN`: false deadlock | only the monitoring process removes a monitor and its alias |
| `GenServer.start` with `timeout: 5` and an `init/1` that waits: `Deadlock` (GPT) | false deadlock | unsupported: "a finite timeout is not modelled" |
| `GenServer.stop` returned `:ok` for a server that was already dead when the reasons matched (Gemini) | `:ok` | exits with `:noproc`, as `proc_lib:stop/3` |
| `GenServer.stop(self())`: `Deadlock` (Gemini) | false deadlock | exits with `{:calling_self, _}` |
| the message `{:"$gla_stop", reason}` sent by a program stopped a server (GPT) | the server ended | a message like any other. The stop request is a mailbox entry of its own kind |
| `GenServer.stop` of a gen_statem reached it as an `info` event (Gemini) | wrong event | handled as for a GenServer (not tested on a statem scenario yet) |
| other `sys` requests to a GenServer reached `handle_info/2` (Gemini) | silently another program | unsupported |
| what a dead process kept (process dictionary, aliases, names given during the run) stayed in the state (Gemini) | more distinct states | cleared when the death is settled |
| a closure that calls a closure it is given as an argument, when that one has effects (Gemini) | unsupported | runs as process code, also through `Enum.each` |
| replay printed `REPRODUCED` without an expectation (GPT) | vacuous verdict | `NO VERDICT`, exit code 2; expectations are checked when the script is written |
| replay dropped turns of processes started during the run without saying so (both) | silent | the script and its output say how many turns were not scheduled |
| a client that ends with `exit(:normal)` was reported as waiting (Gemini) | `:waiting` | `{:exit, :normal}` |
| "still waiting" read as a deadlock (GPT) | `:waiting` | `:waiting (not finished N ms after the last turn)` |
| the translation has no time limit (GPT) | a translation that grows without end hangs the check | `translate_timeout:` (300 s), then inconclusive without starting TLC. Every result says how long translation and TLC took and how large the module is |

Found on the way: a list with a tail that is not a list (`[alias | ref]`,
which `gen:call` builds) ended the process with an exit named
`$gla_improper_list`, which a `try` could catch. It stops the check as
unsupported now.

`stop` after the fix follows `proc_lib:stop/3` in what the caller sees:
the server answers the request before it ends, and the result is `:ok`
only when it answered and then ended with the reason asked for. A
server that ended on its own before taking the request is
`{{reason, {:sys, :terminate, _}}, {GenServer, :stop, _}}`.

## Wording corrected

The standalone Tracker replay said nothing is left to the scheduler. The
shard's own first heartbeat is set at a random moment in the first
quarter of the period (0 to 11.5 days with the 46 day period): that it
falls inside a run of the test is very unlikely, not impossible. The
text says so now.

## Not adopted

- Recycling the identity of a dead spare process (Gemini). A pid names
  one process for the whole run: a monitor or a stored pid of the dead
  process must not come to mean its successor.
- Modelling the start timeout (GPT gave both options): unsupported
  instead, until a scenario needs the timeout itself.
- `[alias | ref]` and `alias: :reply_demonitor` (Gemini): improper
  lists are not in the term model. `GenServer.call` and
  `:gen_statem.call` do not need them (the kernel has calls); `gen:call`
  from Erlang code stops as unsupported.
- Symmetry and simulation mode (Gemini), state-space reductions
  generally: after the real supervision tree shows where time goes
  (GPT). For the supervision fixtures the cost is reading a 2 to 5 MB
  module, not states.

## Verification

Default suite and the slow suite on this commit: see the commit
message. The slow suite had not been run to its end since `56109c6`.
