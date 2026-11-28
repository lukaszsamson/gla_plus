%{
  name: "cli_pending_timer",
  files: ["test/fixtures/pending_timer.ex"],
  clients: [c1: {Fix.PendingTimer, :run, []}],
  keep_alive: [:c1],
  bounds: %{max_timer_fires: 0}
}
