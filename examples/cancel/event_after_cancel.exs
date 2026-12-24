# One process publishes an event while another cancels the subscription;
# the feed confirms by itself.
# Expected: a counterexample (GlaPlus.Laws.Distributed.no_events_after_cancel/2).
%{
  name: "example_event_after_cancel",
  files: ["feed.ex"],
  servers: [
    dispatcher: {Example.Dispatcher, nil},
    reader: {Example.Subscriber, nil},
    feed: {Example.Feed, {:feed, {:pid, :dispatcher}, {:pid, :reader}}}
  ],
  clients: [
    publisher: {Example.FeedClients, :publish, [{:pid, :feed}, :e1]},
    canceller: {Example.FeedClients, :cancel, [{:pid, :feed}, {:pid, :reader}]}
  ],
  invariants: [GlaPlus.Laws.no_events_after_cancel({Example.FeedLaws, :history})],
  cover_finally: [{Example.FeedLaws, :event_then_cancel}]
}
