%{
  name: "spike_as_mutant",
  ebin: [System.fetch_env!("SPIKE_MUTANTS") <> "/stream"],
  files: ["campaigns/stdlib_spike/async_stream/client.ex"],
  clients: [c1: {Spike.AS, :four, []}],
  keep_alive: [:c1],
  task_stream: :source,
  async_signals: false,
  clock: :quiet,
  invariants: [{Spike.AS.Props, :at_most_two}],
  cover: [{Spike.AS.Props, :two_at_once}],
  bounds: %{max_mailbox: 8, max_int: 5000, max_spawns: 6}
}
