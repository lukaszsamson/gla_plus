defmodule Fix.ReplayTimers do
  @moduledoc false
  # A real timer that runs while other steps are taken
  # (test/step176_replay_timers_test.exs).

  def race(bob, ms) do
    ref = :erlang.start_timer(ms, self(), :t)
    send(bob, {:ping, self()})

    receive do
      :pong -> :pong
      {:timeout, ^ref, :t} -> :timeout
    end
  end

  def ponger(_alice) do
    receive do: ({:ping, from} -> send(from, :pong))
    :ok
  end

  def late_cancel(bob, ms) do
    ref = :erlang.start_timer(ms, self(), :t)
    send(bob, {:ping, self()})
    receive do: (:pong -> :ok)
    is_integer(:erlang.cancel_timer(ref))
  end

  # after the pong, look whether the timeout is there
  def peek(bob, ms) do
    ref = :erlang.start_timer(ms, self(), :t)
    send(bob, {:ping, self()})
    receive do: (:pong -> :ok)

    receive do
      {:timeout, ^ref, :t} -> :late
    after
      0 -> :early
    end
  end

  # the timer fires while its process waits in a call to the other node
  def call_over(bob, ms) do
    ref = :erlang.start_timer(ms, self(), :t)
    answer = GenServer.call(bob, :hold, :infinity)
    receive do: ({:timeout, ^ref, :t} -> answer)
  end

  # ... which answers after a time of its own
  def holds(_alice, ms) do
    receive do
      {:"$gen_call", from, :hold} ->
        ref = :erlang.start_timer(ms, self(), :held)
        receive do: ({:timeout, ^ref, :held} -> GenServer.reply(from, :held))
        :ok
    end
  end

  # two timers of one process, with a round trip behind both
  def two(bob, ms) do
    one = :erlang.start_timer(ms, self(), :one)
    two = :erlang.start_timer(ms, self(), :two)
    true = is_integer(:erlang.cancel_timer(one))
    receive do: ({:timeout, ^two, :two} -> :ok)
    send(bob, {:ping, self()})
    receive do: (:pong -> :done)
  end

  def not_result(view, value), do: view.result.alice != {:ok, value}
end
