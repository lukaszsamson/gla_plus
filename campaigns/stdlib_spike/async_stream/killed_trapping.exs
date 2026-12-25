%{
  name: "spike_as_killed_trapping",
  files: ["campaigns/stdlib_spike/async_stream/client.ex"],
  clients: [c1: {Spike.AS, :killed_trapping, []}],
  keep_alive: [:c1],
  task_stream: :source,
  async_signals: false,
  clock: :quiet,
  expect_exit: [spawned2: :killed],
  finally: [{Spike.AS.Props, :kill_seen}],
  checks: [
    :one_outcome,
    :no_stray_messages,
    :no_leftover_processes,
    :no_leftover_monitors,
    :no_leftover_timers
  ],
  bounds: %{max_mailbox: 8, max_int: 5000, max_spawns: 6}
}
