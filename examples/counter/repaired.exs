# The same two clients with one call each. Expected: a pass.
%{
  name: "example_repaired",
  files: ["examples/counter/counter.ex"],
  servers: [counter: {Example.Counter, 0}],
  clients: [
    alice: {Example.Client, :increment_atomically, [{:pid, :counter}]},
    bob: {Example.Client, :increment_atomically, [{:pid, :counter}]}
  ],
  bounds: %{max_int: 2},
  props: "examples/counter/counter_props.tla",
  invariants: ["NoLostIncrement"],
  observe: true
}
