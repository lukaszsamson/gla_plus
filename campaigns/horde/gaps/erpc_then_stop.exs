# mix gla.check campaigns/horde/gaps/erpc_then_stop.exs
# COUNTEREXAMPLE NoCrash; no process has crashed on the BEAM.
%{
  name: "horde_gap_erpc_then_stop",
  files: ["campaigns/horde/gaps/erpc_then_stop.ex"],
  nodes: [left: [:alice], right: [:bob]],
  clients: [
    alice: {HC.ErpcThenStop, :ask, [{:pid, :bob}]},
    bob: {HC.ErpcThenStop, :idle, []}
  ]
}
