defmodule FlushProbe do
  def init(parent), do: {:ok, parent}

  def handle_load(:hold, parent) do
    send(parent, :held)
    receive do: (:release -> parent)
  end

  def handle_load(_event, parent), do: parent

  def notify({:flushed, count}, parent) do
    send(parent, {:flushed, count})
    parent
  end

  def notify(_event, parent), do: parent

  def handle_info(:marker, parent) do
    send(parent, :done)
    {:noreply, parent}
  end

  def run(limit) do
    opts = %{sync_mode_qlen: 1, drop_mode_qlen: 2, flush_qlen: limit, burst_limit_enable: false}
    {:ok, pid, ref} = :logger_olp.start_link(__MODULE__, __MODULE__, self(), opts)
    # Queue two casts before the first load picks the mode for the caller.
    :ok = :sys.suspend(pid)
    :ok = :logger_olp.load(ref, :hold)
    :ok = :logger_olp.load(ref, :trigger)
    :ok = :sys.resume(pid)

    receive do
      :held -> :ok
    after
      5_000 -> raise "not held"
    end

    t = System.monotonic_time(:millisecond)
    :ok = :logger_olp.load(ref, :abandoned)
    elapsed = System.monotonic_time(:millisecond) - t
    true = elapsed >= 4900
    # With the timed-out request and this marker queued, processing
    # :trigger sees two messages. Only the lower threshold flushes.
    send(pid, :marker)
    send(pid, :release)

    receive do
      :done -> :ok
    after
      5_000 -> raise "no marker"
    end

    Process.unlink(pid)
    :ok = :logger_olp.stop(ref)
    {:messages, messages} = Process.info(self(), :messages)

    case {limit, messages} do
      {3, []} -> :clean
      {2, [{[:alias | ref], :dropped}, {:flushed, 1}]} when is_reference(ref) -> :late_reply
    end
  end
end

for limit <- [3, 2] do
  result = Task.await(Task.async(fn -> FlushProbe.run(limit) end), 15_000)
  IO.puts("flush limit #{limit}: #{result}")
end
