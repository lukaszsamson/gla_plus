# The same session, which asks the replica for at least its own write.
# Expected: a pass.
%{
  name: "example_own_read",
  files: ["replica.ex"],
  servers: [
    replica: {Example.Replica, nil},
    primary: {Example.Primary, {:pid, :replica}}
  ],
  clients: [
    alice: {Example.Session, :write_and_read_own, [{:pid, :primary}, {:pid, :replica}]}
  ],
  finally: [GlaPlus.Laws.read_your_writes({Example.SessionLaws, :history})],
  cover: [{Example.SessionLaws, :read_overtakes}]
}
