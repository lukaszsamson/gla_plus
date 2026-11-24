# Three UNMODIFIED Phoenix.Tracker.Shard processes (phoenix_pubsub 8ebb24e)
# running the sequence of the T1 issue draft. Around them: a model of
# Phoenix.PubSub written in Elixir (Fix.Net), stubs for timers, links and
# generated values, and a driver. See test/fixtures/shard_model.ex.
ebin = "_gla/upstream/phoenix_pubsub-8ebb24e/_build/dev/lib/phoenix_pubsub/ebin"

shard = fn node ->
  {Phoenix.Tracker.Shard,
   [
     Fix.ShardTracker,
     [],
     [
       name: :"gla_#{node}",
       pubsub_server: node,
       broadcast_period: 1,
       # send the clock every period even when nothing changed
       max_silent_periods: 0,
       down_period: 10,
       permdown_period: 20,
       clock_sample_periods: 1
     ]
   ]}
end

s = Fix.ShardStubs

%{
  name: "shard_t1",
  ebin: [ebin],
  files: ["test/fixtures/shard_model.ex"],
  modules: [
    Phoenix.Tracker.Shard,
    Phoenix.Tracker.State,
    Phoenix.Tracker.Clock,
    Phoenix.Tracker.DeltaGeneration,
    Phoenix.Tracker.Replica
  ],
  servers: [net: {Fix.Net, nil}, owner: shard.(:owner), peer: shard.(:peer), obs: shard.(:obs)],
  registered: [:net, :owner, :peer, :obs],
  clients: [driver: {Fix.ShardDriver, :t1, [:retrack, 2]}],
  stubs: %{
    # the network
    {Phoenix.PubSub, :node_name, 1} => {s, :node_name},
    {Phoenix.PubSub, :subscribe, 3} => {s, :subscribe},
    {Phoenix.PubSub, :unsubscribe, 2} => {s, :unsubscribe},
    {Phoenix.PubSub, :broadcast_from!, 4} => {s, :broadcast_from!},
    {Phoenix.PubSub, :direct_broadcast!, 4} => {s, :direct_broadcast!},
    # timers: the driver triggers heartbeats
    {Process, :send_after, 3} => {s, :send_after},
    {:erlang, :send_after, 3} => {s, :send_after},
    {Phoenix.Tracker.Shard, :send_stuttered_heartbeat, 2} => {s, :send_stuttered_heartbeat},
    # links and exits: no process dies here
    {:erlang, :process_flag, 2} => {s, :flag},
    {:erlang, :link, 1} => {s, :link},
    {:erlang, :unlink, 1} => {s, :unlink},
    # generated values the shard never compares, and the clock
    {:erlang, :make_ref, 0} => {s, :make_ref},
    {Phoenix.Tracker.Shard, :random_ref, 0} => {s, :random_ref},
    {Phoenix.Tracker.Shard, :namespaced_topic, 1} => {s, :namespaced_topic},
    {Phoenix.Tracker.Replica, :unique_vsn, 0} => {s, :unique_vsn},
    {Phoenix.Tracker.Replica, :now_ms, 0} => {s, :now_ms}
  },
  props: "scenarios/shard_props.tla",
  invariants: ["NoSilentDivergence", "NotificationsMatchState", "PidIndexMatchesValues"],
  observe: true,
  bounds: %{max_mailbox: 6, min_int: 0, max_int: 1000},
  timeout: 1200,
  workers: "auto"
}
