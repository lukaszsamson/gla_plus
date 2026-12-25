alias Campaign.CheckerServer

%{
  name: "compiler_checker",
  files: ["checker.ex"],
  modules: [Module.ParallelChecker],
  clients: [c1: {Campaign.Verify, :run, [1]}],
  keep_alive: [:c1],
  clock: :quiet,
  shared_ets: true,
  stubs: %{
    {:proc_lib, :start_link, 3} => {CheckerServer, :start},
    {:proc_lib, :init_ack, 1} => {CheckerServer, :ack},
    {:gen_server, :enter_loop, 3} => {CheckerServer, :enter},
    {:elixir_config, :get, 1} => {CheckerServer, :config},
    {:erlang, :system_info, 1} => {CheckerServer, :schedulers},
    {Code, :get_compiler_option, 1} => {CheckerServer, :option},
    {Module.Types, :warnings, 6} => {CheckerServer, :warnings},
    {Module.Behaviour, :check_behaviours_and_impls, 6} => {CheckerServer, :behaviours}
  },
  finally: [{Campaign.Verify, :both, [1]}],
  checks: [:no_leftover_processes, :no_leftover_timers, :no_stray_messages],
  bounds: %{max_mailbox: 8, max_int: 20000, max_spawns: 3},
  timeout: 45
}
