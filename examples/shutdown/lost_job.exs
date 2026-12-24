# One process submits two jobs while another stops the worker.
# Expected: a counterexample (GlaPlus.Laws.Distributed.clean_handoff/4).
%{
  name: "example_lost_job",
  files: ["worker.ex"],
  servers: [
    journal: {Example.Jobs, nil},
    successor: {Example.Jobs, nil},
    worker: {Example.Worker, {:forget, {:pid, :journal}, {:pid, :successor}}}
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
