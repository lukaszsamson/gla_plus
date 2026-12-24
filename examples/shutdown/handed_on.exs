# The same with a worker that hands on what it has not done.
# Expected: a pass.
%{
  name: "example_handed_on",
  files: ["worker.ex"],
  servers: [
    journal: {Example.Jobs, nil},
    successor: {Example.Jobs, nil},
    worker: {Example.Worker, {:hand_on, {:pid, :journal}, {:pid, :successor}}}
  ],
  clients: [
    client: {Example.WorkerClients, :submit, [{:pid, :worker}, [:j1, :j2]]},
    stopper: {Example.WorkerClients, :stop, [{:pid, :worker}]}
  ],
  finally: [
    GlaPlus.Laws.clean_handoff(
      {Example.WorkerLaws, :accepted},
      {Example.WorkerLaws, :done},
      {Example.WorkerLaws, :handed_on}
    )
  ],
  cover: [{Example.WorkerLaws, :stopped_early}]
}
