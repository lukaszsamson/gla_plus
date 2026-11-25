# Step 12: gen_statem

A scenario can now contain gen_statem processes:

```elixir
statems: [door: {Fix.Door, 42}],
clients: [c1: {Client, :enter, [{:pid, :door}]}]
```

The kernel runs the gen_statem event loop; the callback module is compiled
like any other code. `:gen_statem.call/2,3`, `cast/2` and `reply/2` are
translated like their GenServer counterparts.

## What is modelled

| | |
|---|---|
| Callback modes | `:state_functions` (one function of arity 3 per state name) and `:handle_event_function`. The mode is read by calling `callback_mode/0` when the model is generated |
| Event types | `{:call, from}`, `:cast`, `:info`, `:internal`, `:state_timeout`, `{:timeout, name}`, `:timeout` |
| Returns | `next_state`, `keep_state`, `keep_state_and_data`, `stop`, `stop_and_reply`, with or without actions; from `init/1`: `{:ok, state, data[, actions]}`, `{:stop, reason}`, `:ignore` |
| Actions | `{:reply, from, value}` (several per return), `:postpone`, `{:next_event, type, content}`, `{:state_timeout, time, msg}`, `{{:timeout, name}, time, msg}`, `{:timeout, time, msg}` and a bare time, `:hibernate` (ignored) |

Rules the kernel follows:

- `next_event` events are handled before anything else, in the order given;
- when the state changes, postponed events are retried, oldest first,
  before the mailbox, and the state timeout is cancelled;
- any event cancels the event timeout; a named timeout replaces the one
  with the same name;
- a timeout of 0 becomes an event at once; other timeouts are timers,
  which fire at any moment within `max_timer_fires` (step 11).

Postponing is gen_statem's selective receive: a postponed event stays out
of the way until the state changes. A call that stays postponed for ever
shows up as a deadlock, with the postponing clause in the trace.

## Not modelled

State enter calls (`:state_enter`), `repeat_state`, `terminate/3`,
`code_change`, `{:timeout, :cancel}`-style and `:update` timeout actions,
and the `:gen_statem.reply/1` list form. A module using state enter is
rejected when the model is generated; the others stop the check as
unsupported when reached.

## Checks

`test/step17_statem_test.exs`, fixtures in `test/fixtures/statem.ex`: a
door with a lock (state functions, a postponed call answered after another
client unlocks) and a light (`handle_event`, state timeout, `next_event`,
zero timeout, `stop_and_reply`). For six cases the model's set of
outcomes is asserted exactly and must contain what 30 runs on the BEAM
give.

## Also in this step

Process names in a scenario may not collide with identifiers of the
hand-written TLA+. That list used to be maintained by hand and was wrong
twice in this step; it is now read from the TLA+ files when the library
is compiled.
