Code.require_file("suite.ex", __DIR__)
ExUnit.start(autorun: false, max_cases: 2, formatters: [], seed: 0)
Process.register(self(), :observer)

for mod <- [JobA, JobB, JobC, JobD] do
  defmodule mod do
    use ExUnit.Case,
      async: __MODULE__ != JobD,
      group: if(__MODULE__ in [JobA, JobB], do: :database)

    test "track the group" do
      send(:observer, {:start, __MODULE__})

      if __MODULE__ in [JobA, JobC] do
        send(:observer, {:waiting, __MODULE__, self()})

        receive do
          :go -> :ok
        after
          5000 -> exit(:no_overlap)
        end
      end

      send(:observer, {:stop, __MODULE__})
    end
  end
end

task = Task.async(fn -> ExUnit.run() end)

jobs =
  for mod <- [JobA, JobC] do
    receive do
      {:waiting, ^mod, pid} -> pid
    after
      5000 -> exit({:not_started, mod})
    end
  end

for pid <- jobs, do: send(pid, :go)
%{failures: 0, total: 4} = Task.await(task)
{[], [JobA, JobB, JobC, JobD], true} = Campaign.Grouped.collect([], [], false)
