for mod <- [JobA, JobB, JobD] do
  defmodule mod do
    def __ex_unit__ do
      %ExUnit.TestModule{
        name: __MODULE__,
        setup_all?: false,
        tests: [%ExUnit.Test{module: __MODULE__, name: :fail}]
      }
    end
  end
end

defmodule Campaign.Failures do
  def run(slots, limit) do
    Campaign.Suite.load([{JobA, nil}, {JobB, nil}, {JobD, nil}])
    Campaign.Suite.run(slots, limit)
    collect([], [])
  end

  def manager, do: {:ok, self()}
  def stats(_, ExUnit.RunnerStats, opts), do: GenServer.start_link(ExUnit.RunnerStats, opts)
  def include_test(_, _, _, _), do: :ok

  # Substitute just the failed test body. The runner decides which
  # modules to start and which failures to count and publish.
  def fail(config, test, _) do
    send(config.runner_pid, {:attempt, test.module})
    %{test | state: {:failed, [:deliberate]}}
  end

  def report(observer, test), do: send(observer, {:reported, test.module})

  def collect(attempts, reports) do
    receive do
      {:attempt, mod} -> collect([mod | attempts], reports)
      {:reported, mod} -> collect(attempts, [mod | reports])
    after
      0 -> {Enum.sort(attempts), reports}
    end
  end

  def limited(view, slots) do
    case view.result.c1 do
      {:ok, {[JobA], [JobA]}} -> true
      {:ok, {[JobB], [JobB]}} when slots == 2 -> true
      {:ok, {[JobA, JobB], [mod]}} when slots == 2 -> mod in [JobA, JobB]
      _ -> false
    end
  end

  def second_first(view), do: view.result.c1 == {:ok, {[JobB], [JobB]}}
  def both_attempted(view), do: match?({:ok, {[JobA, JobB], [_]}}, view.result.c1)
end
