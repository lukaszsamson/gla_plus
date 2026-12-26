defmodule Campaign.Suite do
  def load(modules) do
    {:ok, _} = ExUnit.Server.start_link([])

    for {mod, group} <- modules do
      ExUnit.Server.add_module(mod, %{async?: mod != JobD, group: group, parameterize: nil})
    end

    ExUnit.Server.modules_loaded(false)
  end

  def run(slots, limit) do
    ExUnit.Runner.run(
      [
        formatters: [],
        seed: 0,
        max_cases: slots,
        max_failures: limit,
        stacktrace_depth: 4,
        repeat_until_failure: 0
      ],
      nil
    )
  end
end

defmodule Campaign.Grouped do
  def run(group) do
    Campaign.Suite.load([{JobA, :database}, {JobB, group}, {JobC, nil}, {JobD, nil}])
    Campaign.Suite.run(2, :infinity)
    collect([], [], false)
  end

  def collect(active, done, overlap) do
    receive do
      {:start, mod} ->
        cond do
          mod == JobD and length(done) != 3 -> :early_sync
          mod == JobA and JobB in active -> :same_group
          mod == JobB and JobA in active -> :same_group
          true -> collect([mod | active], done, overlap or active != [])
        end

      {:stop, mod} ->
        true = mod in active
        collect(List.delete(active, mod), [mod | done], overlap)
    after
      0 -> {active, Enum.sort(done), overlap}
    end
  end

  def exclusive(view), do: match?({:ok, {[], [JobA, JobB, JobC, JobD], _}}, view.result.c1)
  def parallel(view), do: view.result.c1 == {:ok, {[], [JobA, JobB, JobC, JobD], true}}
end
