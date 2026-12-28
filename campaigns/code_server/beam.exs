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

    {failures, expected} =
      case mode do
        "success" -> {0, [@ok, @ok, @ok]}
        "retry" -> {1, [@failed, @ok, @ok]}
        "failure" -> {3, [@failed, @failed, @failed]}
      end

    finish(loader, [newer.pid, older.pid], failures)
    actual = Task.await_many([first, older, newer])
    IO.inspect(actual, label: "#{mode} (first, older, newer)")
    ^expected = actual

    true = :erlang.module_loaded(@sample) == (mode != "failure")
    if mode != "failure", do: true = apply(@sample, :ready, [])
    {active, waiting} = status()
    false = Map.has_key?(active, @sample)
    false = Map.has_key?(waiting, @sample)
  end

  defp start, do: Task.async(&Campaign.Loader.ensure/0)

  # OTP 28 retries the most recently queued request first.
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

  # Read OTP 28's #state{} to establish the actual queue order.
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
