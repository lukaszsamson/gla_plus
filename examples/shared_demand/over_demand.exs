# Two publishers with an event and two events for a consumer that asked for two.
# Expected: a counterexample (GlaPlus.Laws.Distributed.demand_respected/2).
%{
  name: "example_over_demand",
  files: ["consumer.ex"],
  servers: [consumer: {Example.Consumer, 2}],
  clients: [
    pubA: {Example.Publisher, :publish, [{:pid, :consumer}, [:a1]]},
    pubB: {Example.Publisher, :publish, [{:pid, :consumer}, [:b1, :b2]]}
  ],
  invariants: [GlaPlus.Laws.demand_respected({Example.ConsumerLaws, :history})],
  cover_finally: [{Example.ConsumerLaws, :both_sent}]
}
