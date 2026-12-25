# Clients of the installed Elixir's own Task.async_stream
# (task_stream: :source). No upstream code is copied here.
defmodule Spike.AS do
  # three elements, two at a time
  def ordered do
    [1, 2, 3]
    |> Task.async_stream(fn x -> x * 2 end, max_concurrency: 2, timeout: :infinity)
    |> Enum.to_list()
  end

  def four do
    [1, 2, 3, 4]
    |> Task.async_stream(fn x -> x end, max_concurrency: 2, timeout: :infinity)
    |> Enum.to_list()
  end

  def crash_trapped do
    Process.flag(:trap_exit, true)

    [1, 2]
    |> Task.async_stream(fn x -> if x == 1, do: exit(:boom), else: x end,
      max_concurrency: 2,
      timeout: :infinity
    )
    |> Enum.to_list()
  end

  def crash_linked do
    [1, 2]
    |> Task.async_stream(fn x -> if x == 1, do: exit(:boom), else: x end,
      max_concurrency: 2,
      timeout: :infinity
    )
    |> Enum.to_list()
  end

  # element 1 never answers and is killed; element 2 answers
  def killed do
    [1, 2]
    |> Task.async_stream(fn x -> if x == 1, do: Process.sleep(:infinity), else: x end,
      max_concurrency: 2,
      timeout: 10,
      on_timeout: :kill_task
    )
    |> Enum.to_list()
  end

  def killed_trapping do
    Process.flag(:trap_exit, true)
    killed()
  end

  # every task may finish or time out: a race of the answer and the kill
  def answer_or_kill do
    [1]
    |> Task.async_stream(fn x -> x end, max_concurrency: 1, timeout: 10, on_timeout: :kill_task)
    |> Enum.to_list()
  end

  # default on_timeout: the caller exits, and catches it
  def timeout_exit do
    [1, 2]
    |> Task.async_stream(fn x -> if x == 1, do: Process.sleep(:infinity), else: x end,
      max_concurrency: 2,
      timeout: 10
    )
    |> Enum.to_list()
  catch
    :exit, {:timeout, {mod, fun, _}} -> {:caught, mod, fun}
  end

  # the reducer stops while a task still runs
  def halted do
    [1, 2]
    |> Task.async_stream(fn x -> if x == 2, do: Process.sleep(:infinity), else: x end,
      max_concurrency: 2,
      timeout: :infinity
    )
    |> Enum.take(1)
  end

  def sup_nolink do
    {:ok, sup} = Task.Supervisor.start_link()

    r =
      sup
      |> Task.Supervisor.async_stream_nolink(
        [1, 2],
        fn x -> if x == 1, do: exit(:boom), else: x end,
        max_concurrency: 2,
        timeout: :infinity
      )
      |> Enum.to_list()

    {r, DynamicSupervisor.which_children(sup)}
  end

  def sup_killed do
    {:ok, sup} = Task.Supervisor.start_link()

    r =
      sup
      |> Task.Supervisor.async_stream_nolink([1], fn _ -> Process.sleep(:infinity) end,
        max_concurrency: 1,
        timeout: 10,
        on_timeout: :kill_task
      )
      |> Enum.to_list()

    {r, DynamicSupervisor.which_children(sup)}
  end
end

defmodule Spike.AS.Props do
  # (the first process started is the stream's monitor process, the
  # others are tasks: no timeout in these scenarios, so no enforcer)
  def at_most_two(view), do: tasks_alive(view) <= 2
  def two_at_once(view), do: tasks_alive(view) == 2
  # must be violated: the invariant looks at something
  def at_most_one(view), do: tasks_alive(view) <= 1

  defp tasks_alive(%{started: []}), do: 0
  defp tasks_alive(%{started: [_ | tasks]}), do: length(for {_, true} <- tasks, do: 1)

  def doubled_in_order(view), do: view.result.c1 == {:ok, [ok: 2, ok: 4, ok: 6]}
  def crash_seen(view), do: view.result.c1 == {:ok, [exit: :boom, ok: 2]}
  def kill_seen(view), do: view.result.c1 == {:ok, [exit: :timeout, ok: 2]}
  def halted(view), do: view.result.c1 == {:ok, [ok: 1]}
end
