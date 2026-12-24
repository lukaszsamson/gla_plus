# The same two buyers at a shop that knows the orders it has charged.
# Expected: a pass.
%{
  name: "example_charged_once",
  files: ["shop.ex"],
  servers: [shop: {Example.Shop, :by_id}],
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
