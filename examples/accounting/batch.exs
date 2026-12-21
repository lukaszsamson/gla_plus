alias Example.Accounting
alias GlaPlus.Laws

# Try :drop for a missing answer or :late for a reply after the end marker.
%{
  name: "example_batch",
  files: ["accounting.ex"],
  nodes: [left: [:alice], right: [:bob]],
  clients: [
    alice: {Accounting, :request, [{:pid, :bob}]},
    bob: {Accounting, :serve, [:all]}
  ],
  keep_alive: [:alice],
  finally: [
    Laws.requests_accounted_for({Accounting, :requests}, {Accounting, :answers}),
    Laws.quiescent_mailboxes([:alice])
  ]
}
