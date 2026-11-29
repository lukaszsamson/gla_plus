# Step 37: regular expressions, and the functions most modules were waiting for

Step 36 ended with what blocks the most modules when calls are followed
through an application: "BIFs without effects that are not written"
(63 modules) and "functions of String and :binary" (58). Listed by
call, both are short:

| modules | call |
|---|---|
| 52 | `erlang:is_port/1` |
| 34 | `re:import/1` (a regular expression written in the code) |
| 15 | `erlang:md5/1` |
| 11 | `binary:copy/2` (was translated; the census did not know) |
| 10 | `Regex.scan/2` |
| 8 | `Process.set_label/1` |
| 8 | `gen_server:send_request/2`, `wait_response/2` |
| 7 | `String.downcase/2` |
| 5 | `String.replace_leading/3`, `Regex.match?/2`, `erlang:make_fun/3` (translated; not known to the census) |

## The small ones

`is_port/1` is `false`: the model has no ports. `Process.set_label/1`
is `:ok`. Also `bnot/1`, `integer_to_list/1`, `list_to_integer/1`,
`atom_to_list/1`, `list_to_atom/1`, `list_to_existing_atom/1`,
`fun_info(fun, :arity)`, `String.downcase/2` and `upcase/2` (the modes
`:default` and `:ascii`), `String.replace_leading/3` and
`replace_trailing/3`, `String.valid?/1`, `String.split/1`,
`binary:matches/2`. 34 calls of them are compared with the BEAM in
`test/step60_fuzz_test.exs`.

## Regular expressions

A `~r/.../` in the code is, in Core Erlang, a call of `re:import/1`
with the compiled pattern and a `%Regex{}` around it that also has the
source. Every function of `Regex` gets to `:re.run/3` through one
private function, `Regex.do_run/3`, which has the struct in its hands.

So `Regex` is translated from Elixir's own source, and only that
function goes somewhere else: to `GlaPlus.Models.Regex.run/4`, a
backtracking matcher written in plain Elixir that the compiler
translates like any library code. `Regex.run/3`, `scan/3`, `replace/4`
(with `\1`, with a function), `split/3` (`parts:`, `trim:`,
`include_captures:`), `named_captures/3`, `match?/2`, `compile/2`,
`names/1` and `escape/1` are Elixir's code. `=~`, `String.match?/2`,
and `String.replace/3,4` and `String.split/2,3` with a regular
expression as the pattern go to them.

The matcher has: literals, `.`, classes (ranges, negation, `\d \w \s`
and their complements, POSIX names), `^ $ \A \z \Z \b \B`, capturing,
named and `(?:)` groups, alternation, `* + ? {n} {n,} {n,m}` greedy and
lazy, backreferences `\1` to `\9`, lookahead; the options caseless,
multiline, dotall, and unicode for patterns and text that are ASCII.
What it gives is what `:re.run/3` gives, with `global`, `offset` and
the `capture` forms Elixir uses.

It does not have: lookbehind, possessive quantifiers, atomic groups,
options written inside the pattern, `\p{..}`, the options extended,
ungreedy and firstline, text that is not ASCII with `u`. Each of them
stops the check as `unsupported`; nothing is matched approximately.

It was compared with `:re.run/3` on the BEAM, without TLC, on generated
patterns (three levels deep, from 27 atoms, 11 quantifiers, anchors,
named groups, lookahead and backreferences), subjects of up to seven
characters, eight sets of compile options and seventeen of run
options. The comparison found two mistakes in the matcher, both fixed:

- `{:match, []}` and `:match` are different answers: `:re` gives
  `:match` for `capture: :none`, for an empty list of groups and for
  `:all_names` of a pattern without names, and `{:match, []}` for
  `:all_but_first` of a pattern without groups.
- With `multiline`, `^` does not match after the line feed that ends
  the text.

After that: 449,812 cases the same, none different; 149 where the
matcher said `unsupported`; 39 patterns `:re` does not compile. The
test in the suite runs 20,000 of them (`GLA_FUZZ_REGEX`,
`GLA_FUZZ_SEED`).

Through the model, 31 calls in `test/step63_regex_test.exs`, each the
BEAM's result.

Two things had to change for it:

- A function of the prelude that stands for a function can call that
  function: inside `Prelude.string_replace/3` a call of
  `String.replace/3` means the original. (It was redirected to itself.)
- `re:import/1` gives a name, `:gla_re_pattern`; its argument, the
  compiled pattern of several hundred bytes, is not translated.

## Not written

- `erlang:md5/1` (15 modules). MD5 needs arithmetic on 32-bit words,
  which TLC's integers do not have; written with smaller words it
  would take TLC seconds per call. It stays a function for the
  scenario to stub.
- `gen_server:send_request/2` and `wait_response/2` (8 modules, all of
  Livebook): a call in two halves. It needs a place in the kernel next
  to the call it has.
- Floats and more than one node: left out on purpose.

## The census

| | entry points | whole modules |
|---|---|---|
| 35 infrastructure applications, the rest of the application stubbed | 468 of 489 (95.7%), was 467 | 116 of 129 (89.9%), was 115 |
| the same, calls followed | 406 of 489 (83.0%), was 377 | 99 of 129 (76.7%), was 85 |
| all 145, stubbed | 1,000 of 1,055 (94.8%), was 987 | 311 of 345 (90.1%), was 301 |
| all 145, calls followed | 903 of 1,055 (85.6%), was 789 | 268 of 345 (77.7%), was 209 |

The census is a static count. It takes every regular expression as
translated; one that uses what the matcher does not have stops the run
that reaches it. How many of the corpus's expressions do was not
counted.

What blocks the most modules now, calls followed: floats (26), BIFs
(23, of them `md5` 15), more than one node (14), String and `:binary`
(13), no Core Erlang (10), `send_request` (9).

## Verification

- Default suite, Elixir 1.21-dev, OTP 28, TLC 1.7.4: 777 passed, 15
  excluded, 2,206 s (745 before; the census ran on the same machine at
  the same time, so the time says little).
- `mix dialyzer` passes; `mix compile --force` gives no warnings.
- Not run for this step: the slow suite, Elixir 1.20.5, OTP 29.
