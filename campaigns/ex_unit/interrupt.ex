defmodule Campaign.Interrupt do
  def run do
    Campaign.Suite.load([{JobA, nil}, {JobB, nil}, {JobC, nil}, {JobD, nil}])
    owner = self()

    runner =
      spawn(fn ->
        Process.put(:observer, owner)
        Campaign.Suite.run(2, :infinity)
      end)

    a = started(JobA)
    b = started(JobB)
    ref = Process.monitor(runner)
    send(runner, {ref, self(), :sigquit})

    # All three messages come from the runner. Check their order.
    :quitting = next()
    :stopped = next()
    ^ref = next()
    false = Process.alive?(a)
    false = Process.alive?(b)

    # The VM normally exits after the acknowledgement.
    true = Process.exit(runner, :shutdown)

    receive do
      {:DOWN, ^ref, :process, ^runner, :shutdown} -> :interrupted
    end
  end

  defp started(mod) do
    receive do
      {:started, ^mod, pid} -> pid
    end
  end

  defp next do
    receive do
      msg -> msg
    end
  end

  def manager, do: {:ok, Process.get(:observer)}

  def run_module(config, mod, _, _, _) do
    send(config.manager, {:started, mod, self()})
    Process.sleep(:infinity)
  end

  def current(_pid), do: nil
  def quitting(owner, _), do: send(owner, :quitting)
  def stop(owner), do: send(owner, :stopped)
  def interrupted(view), do: view.result.c1 == {:ok, :interrupted}
end
