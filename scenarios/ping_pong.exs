# Two servers that call each other; one client starts each. Buggy.
%{
  name: "ping_pong",
  files: ["test/fixtures/ping_pong.ex"],
  servers: [pa: {Fix.Ping, {:pid, :pb}}, pb: {Fix.Ping, {:pid, :pa}}],
  clients: [
    c1: {Fix.PingClient, :start, [{:pid, :pa}]},
    c2: {Fix.PingClient, :start, [{:pid, :pb}]}
  ],
  bounds: %{max_mailbox: 2, min_int: 0, max_int: 1},
  props: "scenarios/ping_props.tla",
  invariants: ["AllPonged"],
  observe: true
}
