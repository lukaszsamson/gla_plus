%{
  name: "spike_as_sup_nolink_async",
  files: ["campaigns/stdlib_spike/async_stream/client.ex"],
  clients: [c1: {Spike.AS, :sup_nolink, []}],
  keep_alive: [:c1],
  task_stream: :source,
  async_signals: true,
  clock: :quiet,
  expect_exit: [spawned3: :boom, spawned4: :boom],
  checks: [:one_outcome, :no_stray_messages],
  bounds: %{max_mailbox: 8, max_int: 5000, max_spawns: 6}
}
