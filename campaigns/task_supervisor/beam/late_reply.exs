# A task given up with Task.ignore/1, or by a Task.await/2 that timed out,
# whose reply comes between the end of the receive and the demonitor:
#
#   elixir campaigns/task_supervisor/beam/late_reply.exs
#
# The task's reference is an alias, and a reply that the caller has not taken
# in when the alias ends is dropped. The caller takes in what has arrived when
# it goes on after it was scheduled out. So the reply stays in its mailbox when
# the caller's time slice ends between the two. The script lets it end at
# another place in every run. With one scheduler the task gets its turn then.
#
# Counts the runs in which the caller has the reply in its mailbox although it
# was told `nil`, or that the time was up.
:erlang.system_flag(:schedulers_online, 1)
{:ok, supervisor} = Task.Supervisor.start_link()
runs = 20_000

given_up = fn
  :ignore, task ->
    Task.ignore(task) == nil

  :await, task ->
    try do
      Task.await(task, 0)
      false
    catch
      :exit, {:timeout, _} -> true
    end

  # The control: Task.shutdown/2 looks for the reply after the task's end.
  :shutdown, task ->
    Task.shutdown(task, :brutal_kill) == nil
end

for how <- [:ignore, :await, :shutdown] do
  {gave_up, late} =
    Enum.reduce(1..runs, {0, 0}, fn n, {gave_up, late} ->
      # (the task is ready to run and gets its turn when the caller's ends)
      task = Task.Supervisor.async_nolink(supervisor, fn -> :done end)
      ref = task.ref
      :erlang.bump_reductions(3_700 + rem(n, 400))

      if given_up.(how, task) do
        receive do
          {^ref, :done} -> {gave_up + 1, late + 1}
        after
          0 -> {gave_up + 1, late}
        end
      else
        {gave_up, late}
      end
    end)

  IO.puts("#{how}: #{late} late replies in #{gave_up} tasks given up (#{runs} runs)")
end
