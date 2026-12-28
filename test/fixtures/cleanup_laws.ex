defmodule Fix.CleanupLaws do
  def idle, do: :done

  def watch(owner) do
    Process.monitor(owner)
    Process.send_after(owner, :watchdog, 5000)
    :watching
  end

  def run(mode, release) do
    {outcome, _, _} = race(mode, release)
    outcome
  end

  def race(mode, release) do
    task =
      Task.async(fn ->
        receive do
          :run -> :done
        end
      end)

    timer = Process.send_after(self(), :watchdog, 5000)
    if release, do: send(task.pid, :run)

    outcome =
      case Task.yield(task, 0) do
        nil ->
          # A yield timeout leaves the task and its monitor in place.
          if mode == :fixed do
            Task.shutdown(task, :brutal_kill)
            Process.cancel_timer(timer)
          end

          :cancelled

        {:ok, :done} ->
          # The reply can precede the task's exit.
          ref = Process.monitor(task.pid)

          receive do
            {:DOWN, ^ref, :process, _, _} -> :ok
          end

          Process.cancel_timer(timer)
          :completed
      end

    {outcome, task, timer}
  end
end
