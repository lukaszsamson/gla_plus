# The same with a request id: the ledger adds an entry once for an id.
# Expected: a pass.
%{
  name: "example_retry_with_id",
  files: ["ledger.ex"],
  nodes: [bank: [:ledger], shop: [:payer, :network]],
  servers: [ledger: {Example.Ledger, []}],
  clients: [
    payer: {Example.Payer, :pay, [{:pid, :ledger}, {:add, :r1, 10}]},
    network: {Example.Network, :cut, [{:pid, :ledger}]}
  ],
  invariants: [{Example.LedgerLaws, :at_most_once}]
}
