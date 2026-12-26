alias Campaign.Admission
alias ExUnit.EventManager

%{
  name: "ex_unit_admission",
  files: ["batch.ex", "admission.ex"],
  modules: [ExUnit.Server, ExUnit.Runner],
  stubs: %{
    {:erlang, :monotonic_time, 0} => {Campaign.Batch, :now},
    {:erlang, :convert_time_unit, 3} => {Campaign.Batch, :convert},
    {System, :trap_signal, 3} => {Admission, :ignore},
    {System, :untrap_signal, 2} => {Admission, :ignore},
    {:erlang, :system_flag, 2} => {Admission, :ignore},
    {Application, :fetch_env!, 2} => {Admission, :callbacks},
    {ExUnit.Filters, :normalize, 2} => {Admission, :filters},
    {EventManager, :start_link, 0} => {Admission, :manager},
    {EventManager, :add_handler, 3} => {Admission, :stats},
    {EventManager, :suite_started, 2} => {Admission, :ignore},
    {EventManager, :suite_finished, 2} => {Admission, :ignore},
    {EventManager, :max_failures_reached, 1} => {Admission, :ignore},
    {EventManager, :stop, 1} => {Admission, :ignore},
    {ExUnit.RunnerStats, :stats, 1} => {Admission, :ignore},
    {ExUnit.RunnerStats, :get_failure_counter, 1} => {Admission, :ignore},
    {ExUnit.Runner, :sigquit, 4} => {Admission, :unexpected},
    {ExUnit.Runner, :run_module, 5} => {Admission, :run_module}
  },
  clients: [c1: {Admission, :run, [2]}],
  keep_alive: [:c1],
  shared_ets: true,
  finally: [{Admission, :correct}],
  bounds: %{max_int: 5_000, max_spawns: 6, max_mailbox: 13, max_stack: 30},
  timeout: 60
}
