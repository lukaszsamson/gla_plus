# Waiting for a definition later in a file

Run from the root of GLA+ on Elixir 1.20.5 and OTP 28.

```sh
mix run campaigns/parallel_compiler/model.exs
for case_name in later hard soft chain; do
  elixir campaigns/parallel_compiler/beam.exs "$case_name" || exit 1
done
```

The two runners share the file descriptions in `files.ex`. The BEAM runner
writes actual Elixir files and compiles them in a fresh VM for each case.
The model uses the installed `Kernel.ParallelCompiler` coordinator and
`Kernel.ErrorHandler` wait protocol. The stand-ins from
`../stdlib_spike/parallel_compiler` replace file compilation, code loading,
checking, diagnostics and some runtime calls. A simulated file reports
each module separately and waits for its acknowledgement.

| Case | Dependency | Required outcome |
| --- | --- | --- |
| later | B needs C, the second definition after A | A, B and C compiled |
| hard | A needs B before the file can define C, and B needs C | Compilation returns errors |
| soft | A can proceed if B is unavailable | A, B and C compiled |
| chain | Three files, A needs B and B needs C, two slots | A, B and C compiled |

The failure case checks for a nonempty error list. It does not check the
diagnostic text or require the compiler to describe a deadlock. The model
also checks for leftover processes and timers. Pass one or more case names
to the model runner to restrict the run.
