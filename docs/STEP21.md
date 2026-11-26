# Step 21: binaries as bytes

Strings were opaque values: equal or not, concatenated, nothing else. A
binary is now a sequence of bytes in the model, which is what the BEAM
has.

## What that gives

| | |
|---|---|
| order | Erlang's: byte by byte. Two strings built at run time can be sorted and used as keys of an ordered table (before: the run stopped as unsupported) |
| sizes | `byte_size/1`, `bit_size/1`, `iolist_size/1` |
| building | `<<...>>` from bytes, integers of 8, 16, 24, ... bits, binaries (whole or `binary-size(n)`), code points (`::utf8`); `iolist_to_binary/1`, `list_to_binary/1` with bytes in the list |
| matching | the same segments in patterns, in function heads, `case` and `receive`: a prefix (`"GET " <> path`), a byte at a time, a length followed by that many bytes, fixed layouts, code points |
| conversions | `binary_to_integer/1`, `Integer.parse/1`, `Integer.to_string/1`, `binary_to_list/1`, `binary_part/3`, `split_binary/2`, `String.to_charlist/1`, atoms to and from strings |
| `String` | `length`, `downcase`, `upcase`, `split/2`, `replace/3`, `trim`, `trim_leading`, `trim_trailing` (with and without what to trim), `starts_with?`, `ends_with?`, `contains?`; `:binary.split/2,3`, `:binary.copy/1`, `:binary.part/3` |
| `inspect/1` | integers, atoms, strings, tuples, lists as Elixir prints them; maps as `%{key => value}` in term order; pids, references and functions by their names in the model |
| any binary literal | newlines, quotes, bytes that are not text |

`test/step31_bytes_test.exs`: 33 cases compared with the BEAM, among them
a framed message (two bytes of length, the body, the rest) built by one
process and taken apart in the `receive` of another, and a line of a text
protocol parsed with `String` functions.

## Limits

- Segments that are not whole bytes (`::size(3)`, bitstrings with a
  length), little-endian, signed and native integers, floats: the run
  stops as unsupported at such a pattern or construction. A negative
  integer written as bytes likewise.
- `String.downcase/1` and `upcase/1` are for ASCII; other text stops the
  run. `String.length/1` counts code points, not graphemes.
- Patterns of `String.split/2`, `replace/3` and the others are binaries
  (or lists of binaries for `starts_with?`, `ends_with?`, `contains?`);
  a regular expression, an empty pattern or options stop the run.
- `inspect/1` does not escape, prints structs as maps and keyword-style
  maps with `=>`.
- An atom made from a string (`String.to_atom/1`) must be an atom the
  program contains.
- The model's integer bounds do not apply to bytes: a byte taken out of a
  binary is an integer up to 255 whatever `max_int` is.

## Census

Infrastructure applications, environment stubbed (489 entry points in 129
modules):

| | Step 16 | Step 20 | Now |
|---|---|---|---|
| Entry points that translate | 60% | 66% | 72% |
| Whole modules | 34% | 40% | 47% |

What blocks most now: closures with effects handed to library functions
(26 entry points), binary patterns with segments that are not whole bytes
(22), `:sys.handle_system_msg/6` (11), `function_exported?/3` with a
computed name (8), `:proc_lib.hibernate/3` (8),
`DynamicSupervisor.start_child/2` (7), `Process.info/2` (7), floats. With
`Process.info`, `:proc_lib`/`:sys` and the small helpers credited in full
the projection is 83% of entry points and 64% of modules.
