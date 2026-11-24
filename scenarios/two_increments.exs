# Two clients increment a counter by reading and then writing. Buggy.
%{
  name: "two_increments",
  files: ["test/fixtures/counter.ex"],
  servers: [srv: {Fix.Counter, 0}],
  clients: [
    c1: {Fix.CounterClient, :increment, [{:pid, :srv}]},
    c2: {Fix.CounterClient, :increment, [{:pid, :srv}]}
  ],
  bounds: %{max_mailbox: 2, min_int: 0, max_int: 2},
  props: "scenarios/counter_props.tla",
  invariants: ["NoLostIncrement"],
  observe: true
}
