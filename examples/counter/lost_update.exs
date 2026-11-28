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
  observe: true
}
