defmodule Campaign.TaskLeaves do
  # One operation: ask for work in a task, wait for a limited time, and give
  # it up in one of the ways Task has. The result can come at any moment.
  alias GlaPlus.Operation

  def run(mode) do
    {:ok, supervisor} = Task.Supervisor.start_link()
    result = Operation.run(:work, fn -> work(mode, supervisor) end)

    # (a task that was given up and goes on is stopped with its supervisor)
    :ok = Supervisor.stop(supervisor)
    result
  end

  defp work(:raised, supervisor) do
    task = Task.Supervisor.async_nolink(supervisor, fn -> exit(:oops) end)
    {:exit, :oops} = Task.yield(task, :infinity)
    :failed
  end

  defp work(mode, supervisor) when mode in [:many, :many_ignore, :await_many] do
    tasks = [Task.Supervisor.async_nolink(supervisor, fn -> :done end)]

    case mode do
      :many -> Task.yield_many(tasks, timeout: 0, on_timeout: :kill_task)
      :many_ignore -> Task.yield_many(tasks, timeout: 0, on_timeout: :ignore)
      :await_many -> Task.await_many(tasks, 0)
    end

    :many
  catch
    :exit, {:timeout, _} -> :timed_out
  end

  defp work(mode, supervisor) do
    task = Task.Supervisor.async_nolink(supervisor, fn -> :done end)

    case mode do
      # The caller looks once and forgets the task.
      :forget -> Task.yield(task, 0)
      # The way the documentation of Task.yield/2 has it.
      :kill -> Task.yield(task, 0) || Task.shutdown(task, :brutal_kill)
      :shutdown -> Task.yield(task, 0) || Task.shutdown(task, :infinity)
      :ignore -> Task.yield(task, 0) || Task.ignore(task)
      :await -> await(task)
    end
  end

  defp await(task) do
    Task.await(task, 0)
  catch
    :exit, {:timeout, _} -> :timed_out
  end
end
