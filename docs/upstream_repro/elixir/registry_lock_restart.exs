# elixir registry_lock_restart.exs
defmodule LockRestart do
  def run(restart?) do
    {:ok, registry} = Registry.start_link(keys: :unique, name: LockTest, partitions: 1)
    [{_, partition, _, _}] = Supervisor.which_children(registry)
    parent = self()

    first =
      Task.async(fn ->
        Registry.lock(LockTest, :key, fn ->
          send(parent, :entered)
          receive do: (:release -> :first)
        end)
      end)

    receive do
      :entered -> :ok
    after
      5000 -> raise "first caller did not enter"
    end

    if restart? do
      Process.exit(partition, :kill)

      wait_until(fn ->
        case Supervisor.which_children(registry) do
          [{_, pid, _, _}] when is_pid(pid) -> pid != partition and Process.alive?(pid)
          _ -> false
        end
      end)
    end

    second = Task.async(fn -> Registry.lock(LockTest, :key, fn -> :second end) end)

    outcome =
      if restart? do
        # The second function has returned. The first is still inside its receive.
        :second = Task.await(second)
        true = Process.alive?(first.pid)
        :overlap
      else
        # Only the control looks at internal state. Wait for actual contention.
        wait_until(fn ->
          %{key: queue} = elem(:sys.get_state(partition), 1)
          :queue.len(queue) == 1
        end)

        :queued
      end

    send(first.pid, :release)
    :first = Task.await(first)
    unless restart?, do: :second = Task.await(second)
    :ok = Supervisor.stop(registry)
    outcome
  end

  defp wait_until(check) do
    true =
      Enum.any?(1..1000, fn _ ->
        Process.sleep(2)
        check.()
      end)
  end
end

IO.puts("Elixir #{System.version()} / OTP #{System.otp_release()}")

for restart? <- [false, true] do
  outcomes = Enum.frequencies_by(1..10, fn _ -> LockRestart.run(restart?) end)
  IO.inspect(outcomes, label: "restart #{restart?}")
end
