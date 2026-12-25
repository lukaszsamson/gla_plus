%{
  name: "spike_as_sup_killed",
  files: ["campaigns/stdlib_spike/async_stream/client.ex"],
  clients: [c1: {Spike.AS, :sup_killed, []}],
  keep_alive: [:c1],
  task_stream: :source,
  async_signals: false,
  clock: :quiet,
  expect_exit: [spawned3: :killed],
  checks: [:one_outcome, :no_stray_messages],
  bounds: %{max_mailbox: 8, max_int: 5000, max_spawns: 6}
}
