%{
  name: "spike_as_crash_linked",
  files: ["campaigns/stdlib_spike/async_stream/client.ex"],
  clients: [c1: {Spike.AS, :crash_linked, []}],
  keep_alive: [:c1],
  task_stream: :source,
  async_signals: false,
  clock: :quiet,
  expect_exit: [c1: :boom, spawned1: :boom, spawned2: :boom, spawned3: :boom],
  checks: [:one_outcome, :no_leftover_processes],
  bounds: %{max_mailbox: 8, max_int: 5000, max_spawns: 6}
}
