# Time: timers in order, the clock, time left.
defmodule Fix.Clock do
  # two timers: the earlier one arrives first
  def two_timers do
    Process.send_after(self(), :late, 40)
    Process.send_after(self(), :early, 10)
    a = receive(do: (m -> m))
    b = receive(do: (m -> m))
    [a, b]
  end

  # the clock has moved by at least the timer's time when its message is here
  def waited do
    t0 = System.monotonic_time(:millisecond)
    Process.send_after(self(), :ding, 30)
    receive(do: (:ding -> :ok))
    System.monotonic_time(:millisecond) - t0 >= 30
  end

  # what is left of the longer timer when the shorter one has fired
  def time_left do
    long = Process.send_after(self(), :long, 50)
    Process.send_after(self(), :short, 20)
    receive(do: (:short -> :ok))
    left = Process.cancel_timer(long)
    left > 0 and left <= 30
  end

  # a point in time, not a duration
  def absolute do
    at = :erlang.monotonic_time(:millisecond) + 25
    ref = :erlang.start_timer(at, self(), :abs, abs: true)

    receive do
      {:timeout, ^ref, :abs} -> :erlang.monotonic_time(:millisecond) >= at
    end
  end

  # a deadline that is checked against the clock: it has passed only after
  # the timer
  def deadline do
    deadline = System.monotonic_time(:millisecond) + 20
    before = System.monotonic_time(:millisecond) >= deadline
    Process.send_after(self(), :wake, 20)
    receive(do: (:wake -> :ok))
    {before, System.monotonic_time(:millisecond) >= deadline}
  end

  # a GenServer's idle timeout and a timer: whichever is due first
  def idle_or_timer(srv) do
    GenServer.cast(srv, {:arm, self()})
    a = receive(do: ({:note, m} -> m))
    b = receive(do: ({:note, m} -> m))
    [a, b]
  end
end

defmodule Fix.Clock.Srv do
  use GenServer
  def init(_), do: {:ok, nil}

  def handle_cast({:arm, peer}, _), do: {:noreply, arm(peer), 10}

  defp arm(peer) do
    Process.send_after(peer, {:note, :timer}, 40)
    peer
  end

  def handle_info(:timeout, peer) do
    send(peer, {:note, :idle})
    {:noreply, peer}
  end
end
