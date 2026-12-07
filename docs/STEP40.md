# Step 40: review round 10; the windows the kernel did not have; a law of a supervision tree

Two reviews of 2884eb4. Every finding was run on the BEAM first. The
plan that came of it is `docs/design/HLD_DRAFT_MERGED.txt`, section 21.

## Verdicts that were wrong

**A message taken for a reply (GPT).** Step 38 wrote `send_request/2`
with the reply as `{Ref, Reply}` and said so as a limitation. It was
more than that: `check_response({r, :unrelated}, r)` is `:no_reply` on
the BEAM and was `{:reply, :unrelated}` in the model, for a message of
the program's own. A request made with `send_request` now carries
`gen.erl`'s tag: the server's `from` is `{pid, [:alias | ref]}` and the
reply is `{[:alias | ref], reply}`, through the kernel's call, its
reply and the receive.

**`:no_dead_pids_in_state` passed with a dead pid in the state (GPT).**
The pid was in the tail of an improper list, which the check did not
look into. It does, and into what a stored closure captured.

**Giving a request up was two steps.** `receive_response/2` after its
timeout took the monitor away and then marked the request; a reply
could come in between and was taken, which the BEAM cannot do (the
alias ends with the monitor). One step of the kernel now. Asked by a
process that did not make the request, it stops the check.

## Where the hand-written parts were wrong (GEMINI)

| | on the BEAM | the model had |
|---|---|---|
| `:global.del_lock/2` | takes the caller's lock; another process holding it under the same requester id keeps it | took it from everybody |
| `Registry.unregister/2` | with the last key, unlinks the caller from the registry | left the link: the registry's end then killed the process |
| a registry and a process that ended | hears of it by a message of its own, later: `lookup/2`, `keys/2`, `count/1` right after the `DOWN` showed the entry 23 times in 3,000 | forgot it at once |
| a gen_statem callback that throws | the thrown value is the result (`init/1` too) | the process ended with `nocatch` |
| `{Timeout, :cancel}` | cancels | stopped the check (not wrong, not there) |

Each is a test in `test/step69_models_test.exs`, compared with the
BEAM. Two older tests that looked a key up right after the owner's
`DOWN` now have two outcomes, as the BEAM has.

Not a bug: `:pg.join/3` of a process that has ended. The BEAM says
`:ok` and lists the member until the scope hears of the end, and so
does the model. And a registry does not refuse a key because its dead
owner is still listed (the review expected `already_registered`):
`Registry.register/3` checks whether the owner is alive, 2,000 of 2,000
on the BEAM.

Corrected from step 39: `Task.async_stream` is not translated from
Elixir's source. Its model (`GlaPlus.Models.TaskStream`) follows
`Task.Supervised.stream/7` statement by statement, but it is a copy
written for the model; the two fixes of November to the stream cannot
show in it.

## Two windows the kernel did not have

Step 39 tried one scenario each for two more of November's fixes and
saw no difference between Elixir 1.20.4 and main. Both reviews said
why, and both were right: the kernel took two things as one moment.

**A receive's timeout and the code after it.** When a receive timed
out, the same step ran the code after it up to and including its first
effect. `Task.await/2` is `receive ... after timeout -> demonitor(ref);
exit(...)`: a reply that arrives after the receive has given up and
before the demonitor had no state to arrive in. It could only come
earlier, where the receive takes it. (For a receive that takes a
message this is harmless: a message that arrives in between queues up
behind and changes nothing. For a timeout it is not.) The timeout is a
step of its own now, always.

**A death and its messages.** A process's end and the delivery of
every `EXIT` and `DOWN` that follows were one moment in which nobody
else moved. On the BEAM they are signals on their way: a process can
find another one gone (`monitor` gives `:noproc`) while the `DOWN` of
a monitor it already had has not arrived. `async_signals: true` lets
processes go on in between. It is an option because it costs states;
by default the old behaviour stays.

With these, three of the fixes, each a client of a few lines and
`checks: [:one_outcome]` (`test/step67_task_fixes_test.exs`):

| fix | wrong outcome | Elixir 1.19.4, 1.20.4 | main |
|---|---|---|---|
| #16064 `Task.ignore/1` | `{nil, {:stray, {ref, :done}}}` | there | not there |
| #16114 `Task.await/2` with a timeout | `{:timeout, {:stray, {ref, :done}}}` | there | not there |
| #16115 `Task.shutdown/1` (with `async_signals`) | `{:exit, :noproc}` for a task that exited with `:boom` | there | not there |

Not tried: the fixes to `DynamicSupervisor` (#16020: one needs a timer
that has expired and whose message is still on its way, which the
kernel does not have), and the two to the stream (see above).

## A law of a supervision tree

`test/step70_supervision_law_test.exs`. Three permanent children under
OTP's own `supervisor`; the third depends on the second. A client
kills the second. Each child tells an observer when it is up, so the
observer's mailbox is the order of initialisation. The law, an Elixir
function of the view:

    def recovers_in_order(view) do
      ups = for {:up, id, pid} <- view.messages.obs, do: {id, pid}

      case ups do
        [wa: _, wb: b1, wc: c1, wb: b2, wc: c2] -> b1 != b2 and c1 != c2
        _ -> false
      end
    end

`:rest_for_one` keeps it under every schedule. `:one_for_one` (the
third child goes on with a dependency that is gone) and `:one_for_all`
(the first is restarted for nothing) give a counterexample that names
the law. What it shows: a project can catch a wrong configuration of
its tree, on the real supervisor, with a property of five lines.

## Two more checks by name

`:no_unexpected_messages`: a GenServer is sent a message that only the
`handle_info/2` of `use GenServer` takes. (`:no_dead_pids_in_state` is
of step 39.)

Looked at and not written: "every call is answered at most once and
never dropped". A second reply is a stray message
(`:no_stray_messages`), a dropped one a client that waits for ever
(`Deadlock`, without being asked). "No stale monitor reference in a
state": the kernel cannot tell a monitor's reference from any other.

## A generator for the gen_statem loop

The loop of gen_statem is written by hand in the kernel. A thrown
result was found wrong by reading; the next mistake should be found by
a machine. `test/step71_statem_fuzz_test.exs` generates sequences of
requests to one state machine that uses state enter calls, postponed
events, `next_event`, replies as actions (also to a caller that was
left waiting), a thrown result, an info message and stopping, and
compares the outcome with the BEAM's. 84 sequences (seeds 20261130 and
7): no difference. Ten in the suite, forty with the day's seed in the
workflow. A machine with state functions, timeouts that fire, and
`{:via, ...}` names is not generated yet.

Generated protocols between processes with `async_signals: true`: 29
of 29 have the BEAM's outcome among the model's.

## Verification

- Default suite, Elixir 1.21-dev, OTP 28, TLC 1.7.4, on the commit
  with the kernel's changes (a receive's timeout as a step, a
  registry's late news, the tag of a request): 822 of 827, 2,274 s
  with other work on the machine (2,231 s in step 38). The five were
  the two hand-written models of step 0, which lacked the new
  constant; with it they pass.
- The other pairs of versions and the tests added since: the
  workflow's run on the pushed commit.
- Slow suite, Elixir 1.21-dev, OTP 28, nothing else running: 15
  passed, 2,056 s (1,967 s in step 38: the timeout that is a step of
  its own costs about 5% there).
- The workflow on the pushed commit: every test job on the five pairs
  and on Elixir main with OTP 29 passed; dialyzer reported the improper
  list `[:alias | ref]` of the request's tag, which is one on purpose
  and is in the list of ignored reports with that reason now.
