# Step 36: the coverage batch, and `demonitor` as the BEAM has it

## A monitor of a process that is gone

Step 35 left a difference written down: `Process.demonitor(ref, [:flush,
:info])` for a monitor of a process that had already ended was `true` on
the BEAM and `false` in the model. The model put the `DOWN` message
(`:noproc`) into the mailbox with the call of `monitor`. The BEAM does
not:

    {pid, r0} = spawn_monitor(fn -> :ok end)
    receive do {:DOWN, ^r0, _, _, _} -> :ok end
    r = Process.monitor(pid)
    x = receive do {:DOWN, ^r, _, _, why} -> why after 0 -> :none end
    {x, Process.demonitor(r, [:info])}

2,000 runs: `{:none, true}` 1,996 times and `{:noproc, false}` 4 times;
with a millisecond of sleep before the second `monitor`, `{:none, true}`
2,000 times. The message arrives some time after the call, and until it
has arrived the monitor is there: `demonitor` takes it away, answers
`true` with `:info`, and no message follows.

The kernel now does that. `monitor` of a process that is gone keeps the
monitor (its `of` is nobody) and a step of its own, `LateDown`, delivers
the message later. It is delivered before time passes and before a run
counts as finished. Both orders are explored, so a program that looks
into its mailbox with `after 0` right after such a `monitor` has two
outcomes in the model, as it has on the BEAM.

Six cases in `test/step60_fuzz_test.exs`. Where the BEAM has a race the
test asks that the BEAM's outcome is one of the model's (`race: true`);
where it has none (`[:flush]` and then nothing is left; the message
awaited, then `demonitor`) the model has to have that one outcome only.

The other two differences of step 35 stay, for these reasons:

- A map with atom keys is enumerated by the BEAM in the order in which
  the atoms were made in that virtual machine, which depends on what was
  loaded before. The model has no such order to follow; it uses the
  names. Code whose result depends on it is wrong on the BEAM as well.
- `String.to_existing_atom/1` for a name the scenario's code does not
  contain: whether the atom exists depends on every module that is
  loaded. The model says it does not exist (review round 6 asked for
  that instead of stopping the run).

## Group leaders

`group_leader/0` and `group_leader/2` (and `Process.group_leader/0,2`).
Every process of a run starts with the same leader, which is not a
process of the model. It can be read, compared, kept, sent inside a
message and given back to `group_leader/2`: what `Phoenix.CodeReloader`,
ExUnit's capture and Livebook do with it. A message *to* it is an I/O
request, which the model does not have: the run stops as `unsupported`,
and so does any other call that is given it (`monitor`, `link`,
`Process.alive?`). A process started during the run has the leader of
the process that started it. `group_leader(Leader, Pid)` for a process
that is gone, or with something that is not a pid, is `badarg`, as on
the BEAM.

## URI

`URI` and `String.Chars.URI` are translated from their source.
`URI.parse/1` is two regular expressions in Elixir; the model has no
`Regex`. `GlaPlus.Prelude.uri_parse/1` takes the same parts byte by
byte, and a call of `URI.parse/1` goes there (also the calls inside
`URI`, such as the one in `URI.merge/2`: a library module calling a
function of its own that the prelude replaces was not redirected
before). It was compared with `URI.parse/1` on 24 chosen strings and
200,000 generated ones over the characters that matter (`:/?#@[]`,
digits, letters, a line feed): no difference. `URI.default_port/1` reads
a table in ETS that Elixir fills when it starts; the model has the eight
schemes of that table.

On the way: `IO.iodata_to_binary/1` for improper lists
(`[userinfo | "@"]`, which `URI.to_string/1` builds), `:binary.last/1`,
`:binary.first/1`.

Not there: `URI.new/1` (`:uri_string`), and a scheme registered with
`URI.default_port/2`.

## Streams whose functions have effects

`Stream.map(list, fn x -> send(pid, x) end)` was `unsupported`: a
stream keeps its function, and the function ran wherever the stream was
enumerated, which was code without effects. Three changes:

- A scenario in which a closure with effects is handed to a function of
  `Stream` is compiled like a scenario with `Task.async_stream`: what a
  function of `Enum` is given may be such a stream, so the function runs
  as process code when the value is one (tested when the call happens;
  for a list nothing changes). That includes the loops compiled in
  place (`Enum.each/2`, `map/2`, `reduce/3` with a closure that has
  effects).
- A closure that has no effect and calls no closure itself, but hands
  closures on to a function that calls them, has a version as process
  code too. `Stream.transform/4` returns
  `&do_transform(enum, start, user, &1, &2, nil, after)`.
- Whether a value "has a closure with effects" looks into tuples, lists
  and maps: `do_transform` carries `{user, last, after}`, a `%Stream{}`
  its list of functions.

16 shapes in `test/step62_lazy_effects_test.exs`, each compared with
the BEAM: `resource/3` with a `receive` (Kino.Control, SweetXml),
`map`, `each` and `run`, `filter` and `take`, `flat_map`, `transform/3`
and `/4` (with a server asked for every element, and with an exception
in the middle: the `after` function runs), `repeatedly`, `unfold`, a
comprehension over a stream, two stages, `with_index` and
`chunk_every`, the same stream enumerated twice, and a stream without
effects in the same module.

## The census counted too much as blocked

"An effect in a closure handed to a library function" was 20 modules in
step 35. The census now says which function:

| modules (counted once per function) | the closure goes to |
|---|---|
| 16 | `spawn/1`, `spawn_link/1`, `spawn_monitor/1` |
| 13 | `Task.async/1`, `Task.Supervisor.start_child/2`, `async/2`, `async_nolink/2`, `Task.async_stream/2` |
| 4 | `Stream.resource/3`, `Stream.transform/4`, `Stream.map/2` |
| 5 | a function that only shares a variable's name with the closure (`to_string/1`) |

(A module can be in more than one line.) The first two lines were never
blocked: the closure is the code of a new process, which the compiler
has translated since step 16. The census did not know. The third line
is what this step wrote. The last is the census's own imprecision and
stays counted as blocked.

| | entry points | whole modules |
|---|---|---|
| 35 infrastructure applications, the rest of the application stubbed | 467 of 489 (95.5%), was 459 | 115 of 129 (89.1%), was 109 |
| the same, calls followed | 377 of 489 (77.1%), was 370 | 85 of 129 (65.9%), was 80 |
| all 145, stubbed | 987 of 1,055 (93.6%), was 953 | 301 of 345 (87.2%), was 276 |
| all 145, calls followed | 789 of 1,055 (74.8%), was 738 | 209 of 345 (60.6%), was 180 |

What blocks the most modules in the last line now: BIFs without
effects that nobody has written yet (63 modules, the only blocker of
17), functions of `String` and `:binary` (58, 21), floats (26, 15),
more than one node (14, 4).

## Generators

`GlaPlus.Fuzz` has eight templates for `URI`; `GlaPlus.Fuzz.Proc` one
for a group leader that is swapped and put back and one for a stream
that waits for messages and sends.

## Verification

- Default suite, Elixir 1.21-dev, OTP 28, TLC 1.7.4: 745 passed, 15
  excluded, 1,743 s (696 before this step: 6 for `demonitor`, 27 for
  group leaders and URI, 16 for streams).
- The first run of the suite on these changes had 10 failures: two
  tests that asserted the old `unsupported` (rewritten), one line of a
  new fixture, and seven from the kernel comparing the group leader
  with an argument that is not a term (counters, and the Finch pool,
  which uses them). The comparison is now made only for the calls that
  take a pid.
- `mix dialyzer` passes; `mix compile --force` gives no warnings.
- Slow suite on commit 98e14b3: 15 passed, 2,426 s. It took 1,879 s
  in step 35 with nothing else running either time: 29% more. Which of
  the changes costs it (the later `DOWN`, the leaders in the state, the
  second version of more closures) has not been measured.
