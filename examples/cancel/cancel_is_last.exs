# The same with the confirmation sent by the dispatcher, behind the events.
# Expected: a pass.
%{
  name: "example_cancel_is_last",
  files: ["feed.ex"],
  servers: [
    dispatcher: {Example.Dispatcher, nil},
    reader: {Example.Subscriber, nil},
    feed: {Example.Feed, {:dispatcher, {:pid, :dispatcher}, {:pid, :reader}}}
  ],
  clients: [
    publisher: {Example.FeedClients, :publish, [{:pid, :feed}, :e1]},
    canceller: {Example.FeedClients, :cancel, [{:pid, :feed}, {:pid, :reader}]}
  ],
  invariants: [GlaPlus.Laws.no_events_after_cancel({Example.FeedLaws, :history})],
  cover_finally: [{Example.FeedLaws, :event_then_cancel}]
}
