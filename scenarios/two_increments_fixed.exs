# Two clients increment a counter by one :inc call each. Repaired.
%{
  name: "two_increments_fixed",
  files: ["test/fixtures/counter_fixed.ex"],
  servers: [srv: {Fix.CounterFixed, 0}],
  clients: [
    c1: {Fix.CounterFixedClient, :increment, [{:pid, :srv}]},
    c2: {Fix.CounterFixedClient, :increment, [{:pid, :srv}]}
  ],
  bounds: %{max_mailbox: 2, min_int: 0, max_int: 2},
  props: "scenarios/counter_props.tla",
  invariants: ["NoLostIncrement"],
  observe: true
}
