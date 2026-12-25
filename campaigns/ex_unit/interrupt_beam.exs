# Exercise the runner's interrupt protocol without signalling the VM.
defmodule Campaign.InterruptReporter do
  use GenServer
  def init(_opts), do: {:ok, nil}

  def handle_cast({:sigquit, _current}, state) do
    send(:observer, :quitting)
    {:noreply, state}
  end

  def handle_cast(_, state), do: {:noreply, state}
  def terminate(_, _), do: send(:observer, :stopped)
end

ExUnit.start(autorun: false, max_cases: 2, formatters: [Campaign.InterruptReporter], seed: 0)
Process.register(self(), :observer)

for mod <- [JobA, JobB, JobC, JobD] do
  defmodule mod do
    use ExUnit.Case, async: __MODULE__ != JobD

    test "wait for interruption" do
      {:monitored_by, [worker]} = Process.info(self(), :monitored_by)
      send(:observer, {:started, __MODULE__, worker, self()})

      receive do
        :finish -> :ok
      after
        10000 -> exit(:not_interrupted)
      end
    end
  end
end

{runner, ref} = spawn_monitor(fn -> ExUnit.run() end)

workers =
  for mod <- [JobA, JobB] do
    receive do
      {:started, ^mod, worker, test} -> {worker, test}
    after
      5000 -> exit({:not_started, mod})
    end
  end

send(runner, {ref, self(), :sigquit})

for expected <- [:quitting, :stopped, ref] do
  receive do
    message -> ^expected = message
  after
    5000 -> exit({:missing, expected})
  end
end

for {worker, test} <- workers do
  false = Process.alive?(worker)
  send(test, :finish)
end

true = Process.alive?(runner)
Process.exit(runner, :shutdown)

receive do
  {:DOWN, ^ref, _, _, :shutdown} -> :ok
after
  5000 -> exit(:runner_stuck)
end

receive do
  {:started, mod, _, _} -> exit({:unexpected_start, mod})
after
  0 -> IO.puts("Interrupted two module workers, no further start")
end
