# What an operation with a task leaves in its caller (Laws.resources_released):
#
#   mix run campaigns/task_supervisor/leaves.exs [mode ...]
alias Campaign.TaskLeaves
alias GlaPlus.{Check, Laws}
file = Path.join(__DIR__, "leaves.ex")
Code.require_file(file)
# (one case has a task that fails)
Logger.configure(level: :none)

# {mode, what is left}. :late: before Elixir 1.21 the reply that comes between
# the end of the receive and the demonitor. It is rare on the BEAM:
# beam/late_reply.exs has a script that hits it.
late = if Version.match?(System.version(), ">= 1.21.0-rc.0"), do: :nothing, else: :late

cases = [
  forget: :monitor,
  kill: :nothing,
  shutdown: :nothing,
  ignore: late,
  await: late,
  many: :nothing,
  many_ignore: late,
  await_many: late,
  raised: :nothing
]

for {mode, left} <- cases, System.argv() == [] or to_string(mode) in System.argv() do
  # On the BEAM: how many of 300 runs leave a monitor or a message.
  count =
    Enum.count(1..300, fn _ ->
      Task.await(
        Task.async(fn ->
          TaskLeaves.run(mode)
          {:messages, messages} = Process.info(self(), :messages)
          {:monitors, monitors} = Process.info(self(), :monitors)
          messages != [] or monitors != []
        end)
      )
    end)

  IO.puts("BEAM #{mode}: #{count} of 300 runs leave something")

  case left do
    :monitor -> true = count > 0
    :nothing -> 0 = count
    :late -> :rare
  end

  scenario = %{
    name: "task_leaves_#{mode}",
    files: [file],
    clients: [c1: {TaskLeaves, :run, [mode]}],
    keep_alive: [:c1],
    # Task.shutdown/2 starts a process of its own, which kills the task if the
    # caller dies between the unlink and the exit signal. It has been told that
    # it can go when shutdown returns, and need not have gone: allowed in the
    # states after the operation, and gone at the end.
    invariants: [Laws.resources_released([:work], allow: [:processes])],
    finally: [Laws.resources_released([:work])],
    cover: [over: Laws.covers_operation(:work)],
    allow_crash: true,
    expect_exit: if(mode == :raised, do: [spawned2: :oops], else: []),
    clock: :quiet,
    bounds: %{max_int: 5000, max_mailbox: 6, max_spawns: 3, max_stack: 30},
    timeout: 120
  }

  result = Check.run(scenario)
  IO.puts(Check.format(result))

  if left == :nothing do
    true = result.kind == :pass and result.exhaustive
  else
    true =
      result.kind == :counterexample and result.property == "GlaPlus.Operation.released/4"

    true = result.reason =~ if(left == :late, do: "left the message", else: "left the monitor")
  end
end
