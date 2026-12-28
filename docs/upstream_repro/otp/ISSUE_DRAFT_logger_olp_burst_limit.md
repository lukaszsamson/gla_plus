# logger_olp admits one extra event when a full burst window expires

With `burst_limit_max_count` set to 1 and `burst_limit_window_time` set to
500 ms, I see two events reach the handler in the first few microseconds
of a new window. The third is dropped. I reproduced this on OTP 27.3.4.21,
28.5.0.11 and 29.2.1.

The [Logger guide](https://www.erlang.org/doc/apps/kernel/logger_chapter.html)
describes the count as the maximum number of events handled within the
window. I expected only the first event to reach the handler.

## Reproduction

Save the script below as `burst.exs` and run `elixir burst.exs`. It starts a
private overload process with a test callback and leaves the VM's logging
configuration alone.

The first event fills the initial window. Its callback waits while the
caller queues `:a`, `:b` and `:c`. Holding the callback prevents an idle
timeout from clearing the count. Once the window has expired the caller
releases the callback. A synchronous `info/1` from the same caller follows
the three loads. The script compares the callback timestamps with the
new window start reported by the overload process.

Expected events after release are `[:a]`. Actual events are `[:a, :b]`.
The timestamps are in microseconds.

```elixir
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
      IO.inspect(for {event, time} <- Enum.reverse(events), do: {event, time - start})
    after
      :ok = :logger_olp.stop(ref)
    end
  end
end

BurstProbe.run()
```

## Possible fix

In `lib/kernel/src/logger_olp.erl`, the expired-window branch of
`limit_burst/1` returns `true`, so the event that opens the new window is
handled. It sets `burst_msg_count` to 0. The next event therefore still
has the entire allowance available.

Could the new window start with a count of 1 to include the event that
opened it?

```erlang
{true,State#{burst_win_ts => BurstWinT1,
             burst_msg_count => 1}}
```

I found this while exercising the burst limiter in [GLA+](https://github.com/lukaszsamson/gla_plus).
The script uses only OTP and Elixir.
