# Step 32: the open tree cases, and the census to 80% of whole modules

## db_connection's tree: the cases left open in step 31

| Scenario | BEAM | Model |
|---|---|---|
| two clients: one kills the connection it holds while the other asks for it | `{:killed, true, :ok}` and `{:held, true}` | the same and nothing else; 788,008 states, 64 minutes with the pass that collects the outcomes (run by hand, in no suite) |
| the pool dies (it is not linked to its starter here) | `{:shutdown, :shutdown, [], true}`: the pool's supervisor and the connection end with `shutdown`, the DynamicSupervisor has no child left, the watcher lives | that, and a second outcome; 42,178 states, about 10 minutes (slow suite) |

The second outcome of the pool's death: the connection process is still
connecting when the pool dies, finds no pool to hand its holder to and
stops with `{:shutdown, :no_more_pool}` before the supervisor shuts it
down. Its supervisor may start it again in between, and the new one
stops the same way, until the watcher's `:sys.terminate/3` reaches the
supervisor or the restart limit does. Three runs on the BEAM did not
show it (the connection there connects at once); the model says it is
possible. In every state the tree is gone in the end and the watcher is
alive.

The path is the watcher's cleanup: its monitor of the pool fires, it
calls `:sys.terminate(pool_supervisor, :shutdown, :infinity)`, the
supervisor shuts its child down.

Needed for it: `process_info(self(), :links)`, which `supervisor.erl`
asks to know whether the `EXIT` of a child that is already gone is still
to come. (The scenario's stub for `process_info` answered `nil` there:
a crash of the supervisor that was the stub's, not the library's. The
tree scenarios no longer stub `:erlang.process_info/2`.)

Still open: the same with the pool's and the connection's timers firing.

## Calls the census counted as missing

Each as a small program compared with the BEAM
(`test/step45_census_batch_test.exs`, 15 cases):

- **Function captures inside a literal** (`{&Mod.fun/2, arg}`,
  `[&a/1, &b/1]`): the literal is built from its parts. The census
  counted every capture in a literal as missing; a capture on its own
  was translated already.
- **`function_exported?/3`** with the name or the arity in a value.
- **BIFs**: `delete_element/2`, `integer_to_binary/2` and
  `integer_to_list/2` (bases 2 to 36), `band`, `bor`, `bxor`, `bsl`,
  `bsr` on integers that are not negative (a negative operand stops the
  check), `nodes/0` (`[]`), `maps:take/2`, `binary:match/2` with one
  binary pattern, `List.Chars.to_charlist/1`.
- **`Kernel`, `Node` and `Base` from their own source**: `struct!/2`,
  `put_in/3`, `pop_in/2`, `=~` with a string, `Node.self/0`,
  `Base.encode16/1`.
- **ETS**: `match/2`, `match_delete/2`, `select_count/2`, `foldl/3`,
  `foldr/3`, as Elixir code over `select/2`, `select_delete/2` and
  `tab2list/1`. `'$$'` in the body of a match specification gave the
  atom `'$$'`; it gives the values of the variables now.
- **The process dictionary**: `get_keys/0,1`, `get/0`, in term order.
- **`Process.sleep/1`**, `:timer.sleep/1`: a receive that accepts
  nothing.
- **`persistent_term`**: `put/2`, `get/1,2`, `erase/1`. Each is a step.
- **`counters` and `atomics`**: `new/2`, `get`, `put`, `add`, `sub`,
  `add_get`, `sub_get`, `exchange`, `compare_exchange`. Each is a step.

Not done: `:dict` (its own source keeps pairs as improper lists),
`erlang:md5/1`, `group_leader/0`.

## Registry, pg, the locks of global

`lib/gla_plus/models/`: three modules written for the model, in Elixir,
over operations of the kernel. The compiler reads `GlaPlus.Models.Registry`
wherever the scenario's code calls `Registry` (also through a value: a
child spec `{Registry, keys: :unique, name: R}` starts it under a
supervisor), and the same for `:pg` and `:global`. Elixir's own
`Registry` is built on ETS tables, partitions and a supervisor of its
own; this stands for what its callers see.

- **Registry**: a process that does nothing, registered under the
  registry's name, and entries `{key, pid, value}` in the kernel.
  `start_link/1`, `child_spec/1` (`keys: :unique | :duplicate`),
  `register/3` (links the caller to the registry, as on the BEAM),
  `unregister/2`, `lookup/2`, `keys/2`, `count/1`, `update_value/3`,
  `dispatch/3`. An entry is gone when its process is.
  `{:via, Registry, {registry, key}}` as a GenServer's name: start,
  `already_started`, call, `whereis`.
- **pg**: `start_link/0,1`, `join`, `leave`, `get_members`,
  `get_local_members`, `which_groups`. On the BEAM a member that has
  ended is still listed until the scope has handled its monitor; the
  model has a step of its own for that, so both answers are explored.
  (My first version removed the member at once; the comparison with the
  BEAM showed the difference.)
- **global**: `set_lock/1,2,3`, `del_lock/1,2` on one node. A lock that
  is taken is refused with `retries: 0`; waiting for it stops the check.

`test/step46_models_test.exs`: 7 cases against the BEAM.

Not modelled: Registry partitions, listeners, metadata, `select`,
`match`; pg's `monitor`; global names.

## Census

Infrastructure applications, 489 entry points in 129 modules:

| | entry points | whole modules |
|---|---|---|
| step 27 (before supervisors) | 76% | 72 (56%) |
| step 31 | 79% | 78 (60%) |
| after the calls above | 86% | 97 (75%) |
| after Registry, pg, global | 87% | 102 (79%) |
| now | 88% | 104 (81%) |

The last line is two modules (`cowboy_clock`, mochiweb's `reloader`)
whose only missing call reads the wall clock (`universaltime/0`,
`localtime/0`): the census now counts those as the environment a
scenario stubs, as it counted `system_time` and `timestamp` already.

All 144 applications: 87% of entry points.

What the number is: every call of the module's callbacks is one the
compiler translates or one a scenario is expected to stub. It is a
static count. It does not say that a scenario for the module exists,
that it stays within bounds, or how much has to be stubbed; a start
with options the kernel refuses still stops a run. The modules that
have been run are the ones in the tests.

What is left (25 modules): binary patterns at bit level (22 entry
points), effects in closures handed to library functions where the
census still counts them (16), floats (12), `:dict` and other Erlang
data structures (8), string functions (7), streams (5), gen_statem state
enter calls (4).
