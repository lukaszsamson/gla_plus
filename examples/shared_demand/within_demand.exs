# The same two publishers, which take room before they send. Expected: a pass.
%{
  name: "example_within_demand",
  files: ["consumer.ex"],
  servers: [consumer: {Example.Consumer, 2}],
  clients: [
    pubA: {Example.Publisher, :publish_reserved, [{:pid, :consumer}, [:a1]]},
    pubB: {Example.Publisher, :publish_reserved, [{:pid, :consumer}, [:b1, :b2]]}
  ],
  invariants: [GlaPlus.Laws.demand_respected({Example.ConsumerLaws, :history})],
  cover_finally: [{Example.ConsumerLaws, :both_sent}]
}
