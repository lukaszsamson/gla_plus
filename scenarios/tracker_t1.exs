# Phoenix.Tracker finding T1 (phoenix_test/verification/T1_ISSUE_DRAFT.md):
# three replicas around the unmodified Phoenix.Tracker.State from
# phoenix_pubsub 8ebb24e. Needs the pinned checkout; see GlaPlus.Upstream.
ebin = "_gla/upstream/phoenix_pubsub-8ebb24e/_build/dev/lib/phoenix_pubsub/ebin"

%{
  name: "tracker_t1",
  ebin: [ebin],
  files: ["test/fixtures/tracker.ex"],
  modules: [Phoenix.Tracker.State, Phoenix.Tracker.Clock, Phoenix.Tracker.DeltaGeneration],
  servers: [
    owner: {Fix.Replica, {:owner, :gla_trk_owner, [:peer, :obs]}},
    peer: {Fix.Replica, {:peer, :gla_trk_peer, [:owner, :obs]}},
    obs: {Fix.Replica, {:obs, :gla_trk_obs, [:owner, :peer]}}
  ],
  clients: [driver: {Fix.TrackerDriver, :t1, [{:pid, :owner}, {:pid, :peer}, {:pid, :obs}]}],
  bounds: %{max_mailbox: 3, min_int: 0, max_int: 100_000},
  props: "scenarios/tracker_props.tla",
  invariants: ["ObserverListsLivePresence"],
  observe: true,
  timeout: 900
}
