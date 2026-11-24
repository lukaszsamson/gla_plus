# A client asks a relay to cast :set to a worker, then reads the worker.
# The relayed cast and the read come from different senders. Buggy.
%{
  name: "relay_race",
  files: ["test/fixtures/relay.ex"],
  servers: [worker: {Fix.Worker, :unset}, relay: {Fix.Relay, {:pid, :worker}}],
  clients: [c1: {Fix.RelayClient, :set_via_relay_then_get, [{:pid, :relay}, {:pid, :worker}]}],
  bounds: %{max_mailbox: 2, min_int: 0, max_int: 1},
  props: "scenarios/relay_props.tla",
  invariants: ["ReadsWhatItSet"],
  observe: true
}
