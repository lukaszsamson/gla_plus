# A private logger overload process with the real monotonic clock.
defmodule BurstProbe do
  @window 500

  def init(parent), do: {:ok, parent}

  # Consume the first slot and hold the callback so that the server cannot
  # reset its count by handling an idle timeout between bursts.
  def handle_load(:hold, parent) do
    send(parent, :held)

    receive do
      :release -> []
    after
      5_000 -> raise "no release"
    end
  end

  def handle_load(event, events), do: [{event, System.monotonic_time(:microsecond)} | events]

  def run do
    opts = %{burst_limit_enable: true, burst_limit_max_count: 1, burst_limit_window_time: @window}
    {:ok, pid, ref} = :logger_olp.start_link(__MODULE__, __MODULE__, self(), opts)
    Process.unlink(pid)

    try do
      :ok = :logger_olp.load(ref, :hold)

      receive do
        :held -> :ok
      after
        5_000 -> raise "first load never arrived"
      end

      for event <- [:a, :b, :c], do: :ok = :logger_olp.load(ref, event)
      Process.sleep(@window + 50)
      send(pid, :release)
      %{cb_state: events, burst_win_ts: start} = :logger_olp.info(ref)
      [{:a, first}, {:b, second}] = Enum.reverse(events)
      true = start <= first and first <= second and second - start < @window * 1000
      IO.puts("limit 1, handled :a and :b in #{second - start} microseconds, dropped :c")
    after
      :ok = :logger_olp.stop(ref)
    end
  end
end

BurstProbe.run()
