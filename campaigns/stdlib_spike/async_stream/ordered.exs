%{
  name: "spike_as_ordered",
  files: ["campaigns/stdlib_spike/async_stream/client.ex"],
  clients: [c1: {Spike.AS, :ordered, []}],
  keep_alive: [:c1],
  task_stream: :source,
  async_signals: false,
  clock: :quiet,
  invariants: [{Spike.AS.Props, :at_most_two}],
  cover: [{Spike.AS.Props, :two_at_once}],
  finally: [{Spike.AS.Props, :doubled_in_order}],
  checks: [
    :one_outcome,
    :no_stray_messages,
    :no_leftover_processes,
    :no_leftover_monitors,
    :no_leftover_timers
  ],
  bounds: %{max_mailbox: 8, max_int: 5000, max_spawns: 6}
}
