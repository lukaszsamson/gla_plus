%{
  name: "spike_as_answer_or_kill",
  files: ["campaigns/stdlib_spike/async_stream/client.ex"],
  clients: [c1: {Spike.AS, :answer_or_kill, []}],
  keep_alive: [:c1],
  task_stream: :source,
  clock: true,
  expect_exit: [spawned2: :killed],
  checks: [:no_stray_messages, :no_leftover_processes, :no_leftover_monitors, :no_leftover_timers],
  bounds: %{max_mailbox: 8, max_int: 12, max_spawns: 6}
}
