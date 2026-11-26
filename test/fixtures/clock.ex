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

  # a receive with a long `after`, and a timer that is due long before it
  def after_and_timer do
    Process.send_after(self(), :early, 10)

    receive do
      :early -> :message
    after
      5_000 -> :timeout
    end
  end

  # the other way round
  def after_before_timer do
    Process.send_after(self(), :late, 5_000)

    receive do
      :late -> :message
    after
      10 -> :timeout
    end
  end

  # a call with a long timeout to a server that answers after 10
  def call_and_timer(srv) do
    try do
      GenServer.call(srv, :answer_later, 5_000)
    catch
      :exit, {:timeout, _} -> :timeout
    end
  end

  # ... and with a short timeout to a server that answers after 500
  def call_times_out(srv) do
    try do
      GenServer.call(srv, :answer_much_later, 10)
    catch
      :exit, {:timeout, _} -> :timeout
    end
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

  def handle_call(:answer_later, from, s) do
    Process.send_after(self(), {:answer, from}, 10)
    {:noreply, s}
  end

  def handle_call(:answer_much_later, from, s) do
    Process.send_after(self(), {:answer, from}, 500)
    {:noreply, s}
  end

  def handle_info({:answer, from}, s) do
    GenServer.reply(from, :answered)
    {:noreply, s}
  end

  def handle_info(:timeout, peer) do
    send(peer, {:note, :idle})
    {:noreply, peer}
  end
end
