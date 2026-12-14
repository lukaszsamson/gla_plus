# A ledger on the node `bank`; a payer on the node `shop` asks it to add
# one entry and asks again after nodedown; the process `network` on `shop` takes
# the link away at any moment.
# Expected: a counterexample of at_most_once/1 (the ledger had added the
# entry when the link went, the reply was lost, and the payer asked again).
%{
  name: "example_retry",
  files: ["ledger.ex"],
  nodes: [bank: [:ledger], shop: [:payer, :network]],
  servers: [ledger: {Example.Ledger, []}],
  clients: [
    payer: {Example.Payer, :pay, [{:pid, :ledger}, {:add, 10}]},
    network: {Example.Network, :cut, [{:pid, :ledger}]}
  ],
  invariants: [{Example.LedgerLaws, :at_most_once}]
}
