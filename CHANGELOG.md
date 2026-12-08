# Changelog

## 0.1.0 (beta)

The first release. GLA+ is a research prototype: a pass is a bounded
check of one scenario under the assumptions the result lists, not a
proof.

### What it does

- Reads the Core Erlang of unmodified Elixir and Erlang modules from
  their debug info and translates it to TLA+ on a hand-written runtime
  (`priv/tla/GlaKernel.tla`); TLC 1.7.4 explores every order of the
  processes' steps. `tla2tools.jar` is fetched on first use and checked
  against a pinned SHA-256; a JDK 11 or newer is needed.
- Scenarios are plain data (`GlaPlus.Scenario`), run with
  `GlaPlus.Check.run/1` or `mix gla.check`. Four results:
  counterexample (with a trace), pass (exhaustive or not, and why
  not), unsupported, inconclusive. Each result lists its assumptions.
- Properties as Elixir functions of a view of the state (`invariants:`,
  `finally:`, `observe:`), generic checks by name (`:one_outcome`,
  `:no_stray_messages`, `:no_leftover_processes`, `:no_leftover_locks`,
  and others), refinement of an abstract specification written with
  TLX or in TLA+ (`refines:`), and predicates in TLA+ (`props:`).
- Laws a library ships for its users' code (`GlaPlus.Laws`).
- `GlaPlus.Laws.holders_alive/3`: no instance names a process that has
  ended as a holder (the fence between the incarnations of a node);
  used in step 111's checks of Group across two halts of a node, a
  journal or snapshot repair, and a shard killed and started again
  (docs/STEP41.md).
- The language: pattern matching, maps, binaries, closures with
  effects, recursion with effects, `try` around effects, the
  `Enumerable` protocol and streams with effects.
- The runtime: GenServer, gen_statem, `receive`, links, exit signals,
  monitors, aliases, timers, an optional clock (`clock: :quiet` or
  `true`), names, the process dictionary, ETS (shared between processes
  with `shared_ets: true`), `persistent_term`, `counters`, `atomics`;
  `supervisor`, `DynamicSupervisor`, `Task`, `sys` and more from their
  own source; models of `Registry`, `:pg` and `:global`.
- Two and three nodes (`nodes:`, `links:`, `auto_connect:`):
  `Node.connect/1` and `Node.disconnect/1`, messages on their way
  between nodes, monitors and links across nodes,
  `:net_kernel.monitor_nodes/1`, `Node.monitor/2`, `:pg` across nodes,
  `:global` on two nodes, and nodes that stop and start again
  (`restart:`, `GlaPlus.Node`).
- The same client code on real `:peer` nodes, to compare with what
  the model says (`GlaPlus.TwoNodes`, `GlaPlus.ThreeNodes`).
- Stubs (`stubs:`) for functions the model cannot run, including
  private functions; `GlaPlus.Model.choose/1` for choices the checker
  explores; `timer_budgets`; `floats: :fractions`.
- `mix gla.check --replay` writes, for a counterexample of a
  single-node scenario without stubs, a script that runs the same
  schedule on the BEAM.
- Guides: getting started, scenarios and properties, distributed
  scenarios, stubs, what a result means; examples under `examples/`.

### Experimental options

- `node_steps: :together` (with `nodes:`): steps of one node that no
  other node can observe are taken together. Off by default. Its
  soundness rests on a written argument and on tests, not on a proof;
  it falls back to the steps apart when a run reaches `:global`, a link
  between two nodes or a node that stops. With it a receive with
  `after 0` that has nothing to take gives up at once, and a sleep
  begins before all other steps even beside an idle server of the node
  (what its step read is looked at again; the check falls back if it
  would have differed).
- The models of two and three nodes are younger than the single-node
  model and have run through fewer programs.

### Known limits

- More than three nodes; `:global` on three nodes, with
  `auto_connect: false`, or after a node has stopped; synchronous calls
  to a process of another node; `Process.exit/2` across nodes; `:erpc`,
  `:rpc`, `Node.spawn`; a distributed `Registry`.
- Replay is single-node and not for scenarios with stubs.
- Floats only as exact fractions; bitstrings that do not end at a whole
  byte; hashes such as `erlang:md5/1`; I/O; the wall clock
  (`System.system_time`, `DateTime.utc_now`) without a stub;
  `System.monotonic_time` without `clock:`.
- `:telemetry` and other libraries that are not translated stop the
  check as unsupported until they are stubbed; Logger calls are
  skipped.
- A large callback module can produce a generated module that TLC
  needs minutes and gigabytes for; some searches in the notes did not
  end.
- The full test suite of the repository runs TLC and takes about two
  hours.
