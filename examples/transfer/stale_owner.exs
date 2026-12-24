# The first owner writes while the lease is transferred to the next one.
# Expected: a counterexample (GlaPlus.Laws.Distributed.fenced_writes/2).
%{
  name: "example_stale_owner",
  files: ["lease.ex"],
  servers: [
    store: {Example.Store, :accept_all},
    lease: {Example.Lease, {:pid, :store}}
  ],
  clients: [
    alice: {Example.Owner, :write, [{:pid, :lease}, {:pid, :store}]},
    bob: {Example.Owner, :take_over, [{:pid, :lease}, {:pid, :store}]}
  ],
  invariants: [GlaPlus.Laws.fenced_writes({Example.StoreLaws, :accepted})],
  cover: [{Example.StoreLaws, :late_write}]
}
