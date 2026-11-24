# Phoenix.Tracker with heartbeat loss chosen by the model checker: each of
# four heartbeats reaches a chosen subset of the other replicas (256
# patterns), followed by two healthy rounds. Unmodified phoenix_pubsub 8ebb24e.
ebin = "_gla/upstream/phoenix_pubsub-8ebb24e/_build/dev/lib/phoenix_pubsub/ebin"

%{
  name: "tracker_lossy",
  ebin: [ebin],
  files: ["test/fixtures/tracker.ex"],
  modules: [Phoenix.Tracker.State, Phoenix.Tracker.Clock, Phoenix.Tracker.DeltaGeneration],
  servers: [
    owner: {Fix.Replica, {:owner, :gla_trk_owner, [:peer, :obs]}},
    peer: {Fix.Replica, {:peer, :gla_trk_peer, [:owner, :obs]}},
    obs: {Fix.Replica, {:obs, :gla_trk_obs, [:owner, :peer]}}
  ],
  clients: [driver: {Fix.TrackerLossyDriver, :run, [{:pid, :owner}, {:pid, :peer}, {:pid, :obs}]}],
  bounds: %{max_mailbox: 4, min_int: 0, max_int: 100_000},
  props: "scenarios/tracker_lossy_props.tla",
  invariants: ["NoSilentDivergence"],
  observe: false,
  timeout: 3000,
  workers: "auto"
}
