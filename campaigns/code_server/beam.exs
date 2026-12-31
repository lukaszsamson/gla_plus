Code.require_file("client.ex", __DIR__)

defmodule LoadProbe do
  @sample :gla_loader_sample
  @ok {:module, @sample}
  @failed {:error, :on_load_failure}

  def run(mode) do
    true = Process.register(self(), :gla_loader_control)
    false = :code.is_loaded(@sample)
    first = start()
    loader = callback()
    older = start()
    queued(first.pid, loader, [older.pid])
    newer = start()
    queued(first.pid, loader, [newer.pid, older.pid])

    {tasks, expected} =
      case mode do
        "success" ->
          finish(loader, [], 0)
          {[first, older, newer], [@ok, @ok, @ok]}

        "retry" ->
          finish(loader, [newer.pid, older.pid], 1)
          {[first, older, newer], [@failed, @ok, @ok]}

        "failure" ->
          finish(loader, [newer.pid, older.pid], 3)
          {[first, older, newer], [@failed, @failed, @failed]}

        "caller_down" ->
          nil = Task.shutdown(newer, :brutal_kill)
          false = Process.alive?(newer.pid)
          # The dead waiter is still at the head. Its retry's loader
          # monitor must advance the queue for the live waiter.
          queued(first.pid, loader, [newer.pid, older.pid])
          finish(loader, [older.pid], 1)
          {[first, older], [@failed, @ok]}

        "loader_down" ->
          ref = Process.monitor(loader)
          Process.exit(loader, :kill)

          receive do
            {:DOWN, ^ref, :process, ^loader, :killed} -> :ok
          after
            5_000 -> raise "on_load worker survived"
          end

          retry = callback()
          queued(newer.pid, retry, [older.pid])
          finish(retry, [], 0)
          {[first, older, newer], [@failed, @ok, @ok]}

        arrival when arrival in ["during_retry", "after_retry"] ->
          send(loader, {:finish, :fail})
          retry = callback()
          queued(newer.pid, retry, [older.pid])

          late =
            if arrival == "during_retry" do
              task = start()
              queued(newer.pid, retry, [task.pid, older.pid])
              finish(retry, [task.pid, older.pid], 1)
              task
            else
              send(retry, {:finish, :fail})
              last = callback()
              queued(older.pid, last, [])
              task = start()
              queued(older.pid, last, [task.pid])
              finish(last, [], 0)
              task
            end

          {[first, older, newer, late], [@failed, @ok, @failed, @ok]}
      end

    actual = Task.await_many(tasks)
    IO.inspect(actual, label: "#{mode} (surviving callers in arrival order)")
    ^expected = actual

    true = :erlang.module_loaded(@sample) == (mode != "failure")
    if mode != "failure", do: true = apply(@sample, :ready, [])
    {active, waiting} = status()
    false = Map.has_key?(active, @sample)
    false = Map.has_key?(waiting, @sample)
  end

  defp start, do: Task.async(&Campaign.Loader.ensure/0)

  # The code server retries the most recently queued request first.
  defp finish(loader, _, 0), do: send(loader, {:finish, :ok})
  defp finish(loader, [], 1), do: send(loader, {:finish, :fail})

  defp finish(loader, [next | remaining], failures) do
    send(loader, {:finish, :fail})
    retry = callback()
    queued(next, retry, remaining)
    finish(retry, remaining, failures - 1)
  end

  defp callback do
    receive do
      {:on_load, pid} -> pid
    after
      5_000 -> raise "missing on_load"
    end
  end

  # Read the code server's #state{} to establish the actual queue order.
  defp status do
    {:status, _, {:module, :code_server}, [_, :running, _, _, state]} =
      :sys.get_status(:code_server)

    {:state, _, _, _, _, _, _, active, waiting} = state
    {active, waiting}
  end

  defp queued(owner, loader, pids, tries \\ 100) do
    {active, waiting} = status()
    {_, ^owner, ^loader} = Map.fetch!(active, @sample)
    expected = Enum.map(pids, &{:get_object_code, &1})
    actual = Map.fetch!(waiting, @sample)

    if actual != expected and tries > 0 do
      Process.sleep(1)
      queued(owner, loader, pids, tries - 1)
    else
      ^expected = actual
    end
  end
end

[mode] = System.argv()
LoadProbe.run(mode)
