# Two buyers at a shop that charges every request; the one that is
# served second asks again.
# Expected: a counterexample (GlaPlus.Laws.Distributed.at_most_once_per_request/3).
%{
  name: "example_charged_twice",
  files: ["shop.ex"],
  servers: [shop: {Example.Shop, :every_request}],
  clients: [
    alice: {Example.Buyer, :buy, [{:pid, :shop}, :a1]},
    bob: {Example.Buyer, :buy, [{:pid, :shop}, :b1]}
  ],
  clock: :quiet,
  bounds: %{max_call_timeouts: 2, max_int: 200},
  finally: [
    GlaPlus.Laws.at_most_once_per_request(
      {Example.ShopLaws, :charged},
      {Example.ShopLaws, :ordered}
    )
  ],
  cover_finally: [{Example.ShopLaws, :asked_again}]
}
