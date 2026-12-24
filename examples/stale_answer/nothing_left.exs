# The same two callers with an alias for each question. Expected: a pass.
%{
  name: "example_nothing_left",
  files: ["quotes.ex"],
  servers: [desk: {Example.Desk, 7}],
  clients: [
    alice: {Example.Caller, :ask_by_alias, [{:pid, :desk}]},
    bob: {Example.Caller, :ask_by_alias, [{:pid, :desk}]}
  ],
  keep_alive: [:alice, :bob],
  clock: :quiet,
  bounds: %{max_int: 200},
  finally: [GlaPlus.Laws.quiescent_mailboxes([:alice, :bob])],
  cover_finally: [{Example.CallerLaws, :asked_again}]
}
