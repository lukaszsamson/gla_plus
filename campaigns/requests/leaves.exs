# What an operation leaves in its caller that asks a server and stops waiting
# (Laws.resources_released):
#
#   mix run campaigns/requests/leaves.exs [mode ...]
alias Campaign.{RequestLeaves, Requests}
alias GlaPlus.{Check, Laws}
files = for file <- ["client.ex", "leaves.ex"], do: Path.join(__DIR__, file)
Enum.each(files, &Code.require_file/1)

# {mode, whether something is left}
cases = [call: false, by_hand: true, abandon: false, wait: true]

for {mode, left?} <- cases, System.argv() == [] or to_string(mode) in System.argv() do
  # On the BEAM: how many of 1000 runs leave a message or a monitor. (The
  # server has answered every request and ended when a run is over.)
  count =
    Enum.count(1..1000, fn _ ->
      Task.await(
        Task.async(fn ->
          RequestLeaves.run(mode)
          {:messages, messages} = Process.info(self(), :messages)
          {:monitors, monitors} = Process.info(self(), :monitors)
          messages != [] or monitors != []
        end)
      )
    end)

  IO.puts("BEAM #{mode}: #{count} of 1000 runs leave something")
  if left?, do: true = count > 0, else: 0 = count

  scenario = %{
    name: "request_leaves_#{mode}",
    files: files,
    modules: [:gen_server, :gen],
    stubs: %{{:gen, :timeout_value, 1} => {Requests, :timeout_value}},
    clients: [c1: {RequestLeaves, :run, [mode]}],
    keep_alive: [:c1],
    # The process that has the server answer is started in the operation, and
    # is no part of what is asked about.
    invariants: [Laws.resources_released([:ask], allow: [:processes])],
    cover_finally: [
      gave_up: Laws.result_in(:c1, ok: :gave_up),
      answered: Laws.result_in(:c1, ok: :released)
    ],
    clock: :quiet,
    bounds: %{
      max_int: 5000,
      max_mailbox: 6,
      max_spawns: 2,
      max_stack: 30,
      max_call_timeouts: 1
    },
    timeout: 120
  }

  scenario = if mode == :wait, do: Map.delete(scenario, :cover_finally), else: scenario
  result = Check.run(scenario)
  IO.puts(Check.format(result))

  if left? do
    true =
      result.kind == :counterexample and result.property == "GlaPlus.Operation.released/4"
  else
    true = result.kind == :pass and result.exhaustive
  end
end
