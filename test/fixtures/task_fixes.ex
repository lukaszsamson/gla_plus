# Three fixes to Elixir's Task of November 2026, each as the smallest
# program that shows the bug (test/step67_task_fixes_test.exs).
defmodule Fix.TaskFixes do
  defp leftover do
    receive do
      message -> {:stray, message}
    after
      0 -> :clean
    end
  end

  # #16064, 4104cd687: Task.ignore/1 leaves the reply in the mailbox
  def ignore do
    task = Task.async(fn -> :done end)
    result = Task.ignore(task)
    {result, leftover()}
  end

  def ignore_only, do: Task.ignore(Task.async(fn -> :done end))

  # #16114, 11b986a33: Task.await/2 that times out leaves the reply
  def await do
    task = Task.async(fn -> :done end)

    result =
      try do
        Task.await(task, 0)
      catch
        :exit, {:timeout, _} -> :timeout
      end

    {result, leftover()}
  end

  # #16020, 6b027706b: Task.await_many/2 whose timer has fired while the
  # last reply was taken leaves the timer's message
  def await_many do
    task = Task.async(fn -> :done end)

    result =
      try do
        Task.await_many([task], 10)
      catch
        :exit, {:timeout, _} -> :timeout
      end

    {result, leftover()}
  end

  # #16115, 25db16c0a: Task.shutdown/1 of a task that has ended, while
  # the DOWN of its monitor is on its way, says :noproc
  def shutdown do
    Process.flag(:trap_exit, true)
    task = Task.async(fn -> exit(:boom) end)
    Task.shutdown(task)
  end

  def stream_exit do
    Process.flag(:trap_exit, true)

    [1]
    |> Task.async_stream(fn _ -> exit(:boom) end, max_concurrency: 1, timeout: :infinity)
    |> Enum.to_list()
  end

  def supervised_stream_exit do
    {:ok, sup} = Task.Supervisor.start_link()

    sup
    |> Task.Supervisor.async_stream_nolink([1], fn _ -> exit(:boom) end,
      max_concurrency: 1,
      timeout: :infinity
    )
    |> Enum.to_list()
  end
end
