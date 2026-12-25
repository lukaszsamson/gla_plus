%{
  name: "spike_pc_pmap",
  files: [
    "campaigns/stdlib_spike/parallel_compiler/stubs.ex",
    "campaigns/stdlib_spike/parallel_compiler/more.ex"
  ],
  modules: [Kernel.ParallelCompiler, Kernel.ErrorHandler],
  clients: [c1: {Spike.PC, :compile, [[:uses_pmap, :one_a], 2]}],
  keep_alive: [:c1],
  expect_exit: [spawned1: :killed, spawned2: :killed],
  clock: :quiet,
  stubs: %{
    {:elixir_compiler, :file, 2} => {Spike.PC.More, :file},
    {Module.ParallelChecker, :get, 0} => {Spike.PC.More, :checker_get},
    {:elixir_module, :compiler_modules, 0} => {Spike.PC.Stubs, :compiler_modules},
    {:code, :ensure_loaded, 1} => {Spike.PC.Stubs, :code_ensure_loaded},
    {:erlang, :process_flag, 2} => {Spike.PC.Stubs, :process_flag},
    {Module.ParallelChecker, :start_link, 1} => {Spike.PC.Stubs, :checker_start},
    {Module.ParallelChecker, :put, 2} => {Spike.PC.Stubs, :checker_put},
    {Module.ParallelChecker, :stop, 1} => {Spike.PC.Stubs, :checker_stop},
    {Module.ParallelChecker, :verify, 2} => {Spike.PC.Stubs, :checker_verify},
    {Path, :expand, 1} => {Spike.PC.Stubs, :same},
    {IO, :puts, 2} => {Spike.PC.Stubs, :write},
    {IO, :write, 2} => {Spike.PC.Stubs, :write},
    {Kernel.ParallelCompiler, :print_error, 5} => {Spike.PC.Stubs, :print_error},
    {Kernel.ParallelCompiler, :to_error, 4} => {Spike.PC.Stubs, :to_error},
    {:erlang, :process_info, 2} => {Spike.PC.More, :process_info},
    {Process, :info, 2} => {Spike.PC.More, :process_info},
    {String, :length, 1} => {Spike.PC.Stubs, :length},
    {String, :pad_leading, 2} => {Spike.PC.Stubs, :pad_leading},
    {Path, :relative_to_cwd, 1} => {Spike.PC.Stubs, :same},
    {Path, :absname, 1} => {Spike.PC.Stubs, :same}
  },
  finally: [{Spike.PC.More, :pmap_ok}],
  checks: [:no_stray_messages, :no_leftover_processes, :no_leftover_timers],
  bounds: %{max_mailbox: 8, max_int: 20000, max_spawns: 6}
}
