# mix gla.check campaigns/task_stream/gaps/relay.exs
# Erlang orders the signals of one pair of processes only, so c1 may see
# :relayed first (beam/relay.exs shows it on the BEAM).
%{
  name: "ts_gap_relay",
  files: ["campaigns/task_stream/gaps/relay.ex"],
  clients: [c1: {TS.Relay, :run, []}],
  async_signals: true,
  checks: [:one_outcome]
}
