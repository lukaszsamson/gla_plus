# Step 39: a repository; a bug of `Task` from the scenario alone; `Agent`

## The repository

https://github.com/lukaszsamson/gla_plus. The workflow of step 38 ran
for the first time; what it found is at the end.

## `Task.ignore/1`

Elixir's main branch got a series of fixes to `Task` and
`DynamicSupervisor` in November 2026. One of them (4104cd687, issue
#16064): `Task.ignore/1` looked for the reply with `after 0` and then
took the monitor away; a reply that arrived between the two stayed in
the caller's mailbox, and `ignore/1` returned `nil`.

`Task` is translated from the source of the Elixir that runs the
check, so the model has that bug wherever that Elixir has it. The
scenario is one client and no property:

    def run do
      task = Task.async(fn -> :done end)
      result = Task.ignore(task)
      {result, receive do m -> {:stray, m} after 0 -> :clean end}
    end

    checks: [:one_outcome]

| Elixir | outcomes |
|---|---|
| 1.19.4, 1.20.4 | `{{:ok, :done}, :clean}`, `{nil, :clean}`, `{nil, {:stray, {ref, :done}}}` |
| main (25b22f7) | `{{:ok, :done}, :clean}`, `{nil, :clean}` |

and `checks: [:no_stray_messages]` gives the run on the first two and
passes on main. `test/step67_task_ignore_test.exs` reads from the
compiled `Task` whether this Elixir has the fix and asserts the side
that belongs to it.

Two more of the fixes were tried with one scenario each (`Task.await/2`
with a timeout of 0, #16114; `Task.shutdown/1` of a task that has
exited, #16115) and did not show a difference between 1.20.4 and main.
Those scenarios are guesses at the shape of the bug, not the reports'
own; the reports have to be read first. Not tried: the two fixes to
`Task.Supervisor.async_stream` and the two to `DynamicSupervisor`.

## `gen_server:receive_response/2` after its timeout

Step 38 stopped the check there. It is `gen.erl`'s code now: the
monitor is taken away, a reply that is in the mailbox is taken, and a
reply that is sent later is dropped (a new operation of the kernel
marks the request as given up, as a call that timed out is). Compared
with the BEAM next to `wait_response/2`, which keeps the request open
and takes the late reply with the next call.

## `Agent`

`Agent` and `Agent.Server` are translated from Elixir's source like
`Task`. The one thing in the way was `fun_info/2` in
`Agent.Server.get_initial_call/1`, which only feeds a crash report; a
fixed value stands for it. `test/step68_agent_test.exs`: three programs
with one outcome compared with the BEAM (`get_and_update`, `cast`,
`stop`, a function that raises), and read-then-write of two callers as
a race. Not there: `Agent.update(agent, Map, :put, args)` with a
library's module (`apply/3` finds functions of the scenario's modules
only).

## One more check by name

`:no_dead_pids_in_state`: when a run has ended, no living server's
state holds the pid of a process that is dead. The leak of a server
that remembers its clients and does not monitor them.

## The first run of the workflow

The default suite in four partitions on six pairs, the generated
programs and dialyzer: of 27 jobs 17 passed the first time. What the
others found:

- **Memory.** The JVM's default heap is a quarter of the machine's
  memory, 4 GB on the runner; the models of `Phoenix.Tracker` and one
  of the stream tests need more, and TLC said so (`inconclusive`).
  `GLA_JAVA_OPTS` hands options to the JVM; the workflow sets
  `-Xmx10g`.
- **Elixir 1.19.5.** The port rule of `URI.parse/1` that step 38 tied
  to "1.20.5 or later" is in 1.19.5 too. The prelude asks the Elixir
  it is compiled with instead of comparing versions.
- **Dialyzer** ran in the test environment and read the tests' support
  code. It runs in `dev`.
