# Two callers at one desk; the one that is served second asks again.
# Expected: a counterexample (GlaPlus.Laws.Distributed.quiescent_mailboxes/2).
%{
  name: "example_left_in_mailbox",
  files: ["quotes.ex"],
  servers: [desk: {Example.Desk, 7}],
  clients: [
    alice: {Example.Caller, :ask, [{:pid, :desk}]},
    bob: {Example.Caller, :ask, [{:pid, :desk}]}
  ],
  keep_alive: [:alice, :bob],
  clock: :quiet,
  bounds: %{max_int: 200},
  finally: [GlaPlus.Laws.quiescent_mailboxes([:alice, :bob])],
  cover_finally: [{Example.CallerLaws, :asked_again}]
}
