# A cast reaches a server while it waits for a nested call's reply.
%{
  name: "busy_cast",
  files: ["test/fixtures/busy.ex"],
  servers: [busy: {Fix.Busy, {:pid, :helper}}, helper: {Fix.Helper, nil}],
  clients: [
    worker: {Fix.BusyClient, :work, [{:pid, :busy}]},
    noter: {Fix.BusyClient, :note, [{:pid, :busy}]}
  ],
  bounds: %{max_mailbox: 3, min_int: 0, max_int: 1},
  props: "scenarios/busy_props.tla",
  invariants: ["Worked"],
  observe: true
}
