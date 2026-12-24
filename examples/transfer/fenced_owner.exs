# The same with a store that checks the token. Expected: a pass.
%{
  name: "example_fenced_owner",
  files: ["lease.ex"],
  servers: [
    store: {Example.Store, :check_token},
    lease: {Example.Lease, {:pid, :store}}
  ],
  clients: [
    alice: {Example.Owner, :write, [{:pid, :lease}, {:pid, :store}]},
    bob: {Example.Owner, :take_over, [{:pid, :lease}, {:pid, :store}]}
  ],
  invariants: [GlaPlus.Laws.fenced_writes({Example.StoreLaws, :accepted})],
  cover: [{Example.StoreLaws, :late_write}]
}
