# Two servers that hand the reply token to each other. Repaired.
%{
  name: "ping_pong_fixed",
  files: ["test/fixtures/ping_pong_fixed.ex"],
  servers: [pa: {Fix.PingFixed, {:pid, :pb}}, pb: {Fix.PingFixed, {:pid, :pa}}],
  clients: [
    c1: {Fix.PingFixedClient, :start, [{:pid, :pa}]},
    c2: {Fix.PingFixedClient, :start, [{:pid, :pb}]}
  ],
  bounds: %{max_mailbox: 2, min_int: 0, max_int: 1},
  props: "scenarios/ping_props.tla",
  invariants: ["AllPonged"],
  observe: true
}
