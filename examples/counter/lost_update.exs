# Two clients increment a counter by reading and then writing.
# Expected: a counterexample (NoLostIncrement).
%{
  name: "example_lost_update",
  files: ["examples/counter/counter.ex"],
  servers: [counter: {Example.Counter, 0}],
  clients: [
    alice: {Example.Client, :increment, [{:pid, :counter}]},
    bob: {Example.Client, :increment, [{:pid, :counter}]}
  ],
  bounds: %{max_int: 2},
  props: "examples/counter/counter_props.tla",
  invariants: ["NoLostIncrement"],
  observe: true,
  # for `mix gla.check --replay`: what the counterexample's schedule ends
  # with on the BEAM. Both clients return :ok either way; the witness is
  # the counter, which is 1 after two increments.
  replay: [counter: {:state, 1}]
}
