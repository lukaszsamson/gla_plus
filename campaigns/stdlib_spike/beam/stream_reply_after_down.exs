# elixir stream_reply_after_down.exs [SECONDS_PER_MODE]
#
# In the model with async_signals: true the :down that the stream's monitor
# process sends can reach the caller before the task's own reply, and the
# :DOWN of a task that ends at once can say :noproc. Does the BEAM show it?
#
# Eight callers enumerate one stream after another. A caller ENDS at its
# first unexpected result and a fresh one takes its place, so nothing left
# by a failed stream can cause the next failure. Outcomes are counted by
# their shape.
seconds = String.to_integer(List.first(System.argv()) || "15")

defmodule Stress do
  def run(name, seconds, queue, flood?, one) do
    stop = System.monotonic_time(:millisecond) + seconds * 1000
    slots = for _ <- 1..8, do: Task.async(fn -> slot(stop, queue, flood?, one, 0, %{}) end)
    results = Task.await_many(slots, :infinity)
    streams = Enum.sum(for {n, _} <- results, do: n)

    odd =
      Enum.reduce(results, %{}, fn {_, o}, acc -> Map.merge(acc, o, fn _, a, b -> a + b end) end)

    IO.inspect({name, streams: streams, unexpected: odd})
  end

  defp slot(stop, queue, flood?, one, n, odd) do
    me = self()

    {caller, ref} =
      :erlang.spawn_opt(fn -> send(me, {:over, caller(stop, one, 0)}) end, [
        :monitor,
        message_queue_data: queue
      ])

    if flood?, do: for(_ <- 1..4, do: spawn(fn -> flood(caller) end))
    {count, last} = receive(do: ({:over, r} -> r))
    receive(do: ({:DOWN, ^ref, _, _, _} -> :ok))

    if last == :time_is_up,
      do: {n + count, odd},
      else: slot(stop, queue, flood?, one, n + count, Map.update(odd, last, 1, &(&1 + 1)))
  end

  # other processes that send to the caller: messages of no interest to the stream
  defp flood(pid) do
    case Process.info(pid, :message_queue_len) do
      nil ->
        :ok

      {_, n} when n < 200 ->
        Enum.each(1..20, fn _ -> send(pid, :noise) end)
        flood(pid)

      _ ->
        Process.sleep(1)
        flood(pid)
    end
  end

  defp caller(stop, one, n) do
    if System.monotonic_time(:millisecond) > stop do
      {n, :time_is_up}
    else
      result =
        try do
          one.()
        catch
          :error, {:badmatch, %{}} -> :caller_crashed_with_badmatch
          kind, reason -> {kind, reason}
        end

      drain()
      if result == :expected, do: caller(stop, one, n + 1), else: {n + 1, result}
    end
  end

  defp drain do
    receive do
      :noise -> drain()
    after
      0 -> :ok
    end
  end

  @opts [max_concurrency: 4, timeout: :infinity]
  def shape(results, want) do
    case results |> Enum.reject(&(&1 == want)) |> Enum.uniq() do
      [] -> :expected
      odd -> {:results_instead_of, want, odd}
    end
  end

  def id(x), do: x && :value
  def boom(_x), do: exit(:boom)

  def linked,
    do:
      1..4 |> Task.async_stream(Stress, :id, [], @opts) |> Enum.to_list() |> shape({:ok, :value})

  def nolink(f, want),
    do:
      Sup
      |> Task.Supervisor.async_stream_nolink(1..4, Stress, f, [], @opts)
      |> Enum.to_list()
      |> shape(want)
end

:logger.set_primary_config(:level, :none)
{:ok, _} = Task.Supervisor.start_link(name: Sup)

IO.puts(
  "Elixir #{System.version()}, OTP #{System.otp_release()}, #{System.schedulers_online()} schedulers"
)

ok = {:ok, :value}

Stress.run(
  "Task.async_stream, default mailbox, other senders",
  seconds,
  :on_heap,
  true,
  &Stress.linked/0
)

Stress.run(
  "Task.async_stream, off_heap, no other senders",
  seconds,
  :off_heap,
  false,
  &Stress.linked/0
)

Stress.run(
  "Task.async_stream, off_heap, other senders",
  seconds,
  :off_heap,
  true,
  &Stress.linked/0
)

Stress.run("nolink, default mailbox, other senders", seconds, :on_heap, true, fn ->
  Stress.nolink(:id, ok)
end)

Stress.run("nolink, off_heap, other senders", seconds, :off_heap, true, fn ->
  Stress.nolink(:id, ok)
end)

Stress.run("nolink, tasks exit(:boom), default mailbox", seconds, :on_heap, false, fn ->
  Stress.nolink(:boom, {:exit, :boom})
end)
