# A fresh VM per case. Both async tests fail if they get to run.
[mode] = System.argv()
slots = if mode == "one", do: 1, else: 2
Process.register(self(), :observer)

defmodule Campaign.Reports do
  use GenServer
  def init(_), do: {:ok, nil}

  def handle_cast({:test_finished, test}, state) do
    send(:observer, {:reported, test.module})
    {:noreply, state}
  end

  def handle_cast(_, state), do: {:noreply, state}
end

ExUnit.start(
  autorun: false,
  max_cases: slots,
  max_failures: 1,
  formatters: [Campaign.Reports],
  seed: 0
)

for mod <- [JobA, JobB, JobD] do
  defmodule mod do
    use ExUnit.Case, async: __MODULE__ != JobD

    setup_all do
      if __MODULE__ == JobA and System.argv() == ["second"] do
        send(:observer, {:hold, self()})

        receive do
          :go -> :ok
        after
          5000 -> exit(:hold_timeout)
        end
      end

      :ok
    end

    test "fails" do
      send(:observer, {:attempt, __MODULE__, self()})

      if System.argv() == ["both"] do
        receive do
          :go -> :ok
        after
          5000 -> exit(:hold_timeout)
        end
      end

      flunk("deliberate")
    end
  end
end

task = Task.async(fn -> ExUnit.run() end)

attempt = fn ->
  receive do
    {:attempt, mod, pid} -> {mod, pid}
  after
    5000 -> exit(:no_attempt)
  end
end

attempts =
  case mode do
    "one" ->
      [{JobA, _}] = [attempt.()]

    "second" ->
      [{JobB, _}] = [attempt.()]

    "both" ->
      jobs = [attempt.(), attempt.()]
      [JobA, JobB] = Enum.sort(Enum.map(jobs, &elem(&1, 0)))
      for {_, pid} <- jobs, do: send(pid, :go)
      jobs
  end

winner =
  receive do
    {:reported, mod} -> mod
  after
    5000 -> exit(:no_report)
  end

true = Keyword.has_key?(attempts, winner)

if mode == "second" do
  receive do
    {:hold, pid} -> send(pid, :go)
  after
    5000 -> exit(:not_held)
  end
end

%{total: 1, failures: 1} = Task.await(task)

receive do
  {:reported, mod} -> exit({:extra_report, mod})
  {:attempt, mod, _} -> exit({:extra_attempt, mod})
after
  0 -> IO.inspect({Enum.sort(Keyword.keys(attempts)), [winner]})
end
