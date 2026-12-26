# elixir stop_killed.exs [SUPERVISORS] [CHILDREN]   (default 3000 100)
#
# Elixir 1.19 and 1.20: a DynamicSupervisor that is killed while it stops its
# children can leave a child behind that nobody asked to stop: it takes the
# link away first and sends the exit signal after that (monitor_child/1,
# exit_child/3). The children are plain processes that do not trap exits.
#
# Row "killed": Process.exit(sup, :kill) a random while after the stop began.
# Row "parent": the supervisor is a child of a Supervisor with shutdown: 0,
# which is stopped; the parent does the killing. A child is left if it is
# alive 100 ms after the supervisor's end.
argv = Enum.map(System.argv(), &String.to_integer/1)
supervisors = Enum.at(argv, 0, 3000)
children = Enum.at(argv, 1, 100)

defmodule Left do
  def child, do: {:ok, spawn_link(fn -> Process.sleep(:infinity) end)}

  def fill(sup, n) do
    for _ <- 1..n do
      spec = %{id: :w, start: {__MODULE__, :child, []}}
      {:ok, pid} = DynamicSupervisor.start_child(sup, spec)
      pid
    end
  end

  def spin(0), do: :ok
  def spin(n), do: spin(n - 1)

  def killed(n) do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    Process.unlink(sup)
    pids = fill(sup, n)
    ref = Process.monitor(sup)
    spawn(fn -> catch_exit(fn -> DynamicSupervisor.stop(sup) end) end)
    spin(:rand.uniform(n * 200))
    Process.exit(sup, :kill)
    finish(ref, pids)
  end

  def parent(n) do
    spec = Supervisor.child_spec({DynamicSupervisor, strategy: :one_for_one}, shutdown: 0)
    {:ok, top} = Supervisor.start_link([spec], strategy: :one_for_one)
    [{_, sup, _, _}] = Supervisor.which_children(top)
    pids = fill(sup, n)
    ref = Process.monitor(sup)
    Supervisor.stop(top)
    finish(ref, pids)
  end

  defp catch_exit(fun) do
    fun.()
  catch
    :exit, _ -> :ok
  end

  defp finish(ref, pids) do
    why = receive do: ({:DOWN, ^ref, _, _, why} -> why)
    Process.sleep(100)
    left = Enum.filter(pids, &Process.alive?/1)
    for pid <- left, do: Process.exit(pid, :kill)
    {why, length(left)}
  end
end

:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")

for {label, fun} <- [killed: &Left.killed/1, parent: &Left.parent/1] do
  rs =
    1..supervisors
    |> Task.async_stream(fn _ -> fun.(children) end, max_concurrency: 6, timeout: 60_000)
    |> Enum.map(fn {:ok, r} -> r end)

  IO.puts(
    "#{label}: #{supervisors} supervisors with #{children} children, " <>
      "#{Enum.count(rs, &match?({:killed, _}, &1))} ended by the kill, " <>
      "#{Enum.count(rs, &match?({_, k} when k > 0, &1))} left children " <>
      "(#{Enum.sum(for {_, k} <- rs, do: k)} children in all)"
  )
end
