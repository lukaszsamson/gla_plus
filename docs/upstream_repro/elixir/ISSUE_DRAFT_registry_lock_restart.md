# Registry.lock/3 allows concurrent execution under the same key after a partition restarts

Two callers can run their functions under the same lock key at the same
time if the Registry partition restarts during the first function. The
Registry supervisor and both callers stay alive. Both calls return
normally.

[Registry.lock/3](https://hexdocs.pm/elixir/Registry.html#lock/3) says
“Only one function can execute under the same `lock_key` at a given
time.” Is that guarantee intended to hold across partition restarts?
If the guarantee lasts only for the lifetime of the partition, could
the docs make that explicit?

## Reproduction

Run `elixir registry_lock_restart.exs` with the script below. It uses
a local Registry with one partition. Neither task registers a name.

1. The first task enters the callback and waits for a release message.
2. Kill the partition with `Process.exit(partition, :kill)` and wait for
   the same supervisor to report a live replacement.
3. Start the second task on the same key. Its call returns while the first
   task is still waiting inside its callback.
4. Send the release message. The first call returns too.

The script deliberately kills the partition. I have no example of a
normal lock operation crashing it. In the control, the partition stays
alive and the second task queues until the first is released. Only that
control uses `:sys.get_state/1` to confirm that the second task is queued.

| Elixir / OTP | No crash | Partition restarted |
| --- | --- | --- |
| 1.19.7 / 27.3.4.21 | 10/10 queued | 10/10 overlapped |
| 1.20.5 / 28.5.0.11 | 10/10 queued | 10/10 overlapped |
| 1.21.0-rc.0 / 29.2.1 | 10/10 queued | 10/10 overlapped |

## Why it happens

In `lib/elixir/lib/registry.ex`, `Registry.Partition.lock/3` gets a
reference from the partition and runs the function in the caller.
The partition monitors the caller. When the partition dies, the caller
continues running and the replacement starts with an empty lock map.
The first caller eventually sends its unlock message to the old PID.

<details>
<summary>registry_lock_restart.exs</summary>

```elixir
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
```

</details>
