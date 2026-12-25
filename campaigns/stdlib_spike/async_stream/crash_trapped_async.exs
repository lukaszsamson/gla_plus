%{
  name: "spike_as_crash_trapped_async",
  files: ["campaigns/stdlib_spike/async_stream/client.ex"],
  clients: [c1: {Spike.AS, :crash_trapped, []}],
  keep_alive: [:c1],
  task_stream: :source,
  async_signals: true,
  clock: :quiet,
  expect_exit: [spawned2: :boom, spawned3: :boom],
  finally: [{Spike.AS.Props, :crash_seen}],
  checks: [
    :one_outcome,
    :no_stray_messages,
    :no_leftover_processes,
    :no_leftover_monitors,
    :no_leftover_timers
  ],
  bounds: %{max_mailbox: 8, max_int: 5000, max_spawns: 6}
}
