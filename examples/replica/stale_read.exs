# A session writes to the primary and reads from the replica.
# Expected: a counterexample (GlaPlus.Laws.Distributed.read_your_writes/2).
%{
  name: "example_stale_read",
  files: ["replica.ex"],
  servers: [
    replica: {Example.Replica, nil},
    primary: {Example.Primary, {:pid, :replica}}
  ],
  clients: [
    alice: {Example.Session, :write_and_read, [{:pid, :primary}, {:pid, :replica}]}
  ],
  finally: [GlaPlus.Laws.read_your_writes({Example.SessionLaws, :history})],
  cover: [{Example.SessionLaws, :read_overtakes}]
}
