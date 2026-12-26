# elixir late_reply.exs [SECONDS_PER_ROW [ROW ...]]   (default 15, all rows)
#
# A caller with message_queue_data: :off_heap, to which other processes send
# as well, can get a task's :down (by way of the stream's helper) before the
# task's own reply. Counted here, for tasks that all return :value:
#   list:    Enum.to_list: {:exit, :normal} for a value, or a MatchError
#   take:    Enum.take(1): is a reply of the closed stream left in, or comes
#            later to, the caller's mailbox?
#   timeout: on_timeout: :kill_task, timeout: 1, tasks of about 1 ms: a reply
#            that comes after :timed_out
#   timeout0: the same with timeout: 0 (Elixir 1.21: a task announces itself
#            to the caller, and that message can come after :timed_out too)
# A caller ends at its first odd outcome; a fresh one takes its place.
{seconds, rows} =
  case System.argv() do
    [] -> {15, []}
    [s | rows] -> {String.to_integer(s), rows}
  end

rows = if rows == [], do: ~w(list take timeout timeout0), else: rows

defmodule Late do
  def value(_), do: :value
  def about_a_ms(_), do: spin(System.monotonic_time(:microsecond) + 850 + :rand.uniform(300))
  defp spin(t), do: if(System.monotonic_time(:microsecond) < t, do: spin(t), else: :value)

  def stream(:timeout) do
    Task.Supervisor.async_stream_nolink(Sup, 1..4, Late, :about_a_ms, [],
      max_concurrency: 4,
      timeout: 1,
      on_timeout: :kill_task
    )
  end

  def stream(:timeout0) do
    Task.Supervisor.async_stream_nolink(Sup, 1..4, Late, :value, [],
      max_concurrency: 4,
      timeout: 0,
      on_timeout: :kill_task
    )
  end

  def stream(_), do: Task.Supervisor.async_stream_nolink(Sup, 1..4, Late, :value, [])

  def once(row) do
    results = if row == :take, do: Enum.take(stream(row), 1), else: Enum.to_list(stream(row))

    case Enum.uniq(results) -- [{:ok, :value}, {:exit, :timeout}] do
      [] -> :ok
      odd -> {:results, odd}
    end
  rescue
    MatchError -> :match_error
  end

  def caller(row, stop, n) do
    if System.monotonic_time(:millisecond) > stop do
      {n, :ok}
    else
      outcome =
        case once(row) do
          :ok -> strays()
          odd -> odd
        end

      if outcome == :ok, do: caller(row, stop, n + 1), else: {n + 1, outcome}
    end
  end

  # everything that is not noise and is there once the stream has returned;
  # a marker sent by way of another process gives late ones some time
  defp strays do
    me = self()
    spawn(fn -> send(me, :marker) end)
    strays(:ok)
  end

  defp strays(seen) do
    receive do
      :noise -> strays(seen)
      :marker -> seen
      {{ref, pos}, :value} when is_reference(ref) and is_integer(pos) -> strays(:stray_reply)
      other -> strays({:stray, elem(other, 0)})
    end
  end

  def noise(pid) do
    case Process.info(pid, :message_queue_len) do
      nil ->
        :ok

      {_, n} when n < 200 ->
        Enum.each(1..20, fn _ -> send(pid, :noise) end)
        noise(pid)

      _ ->
        Process.sleep(1)
        noise(pid)
    end
  end

  def slot(row, queue, stop, n, odd) do
    me = self()

    {pid, ref} =
      :erlang.spawn_opt(fn -> send(me, {:over, caller(row, stop, 0)}) end, [
        :monitor,
        message_queue_data: queue
      ])

    for _ <- 1..4, do: spawn(fn -> noise(pid) end)
    {count, last} = receive(do: ({:over, r} -> r))
    receive(do: ({:DOWN, ^ref, _, _, _} -> :ok))

    if last == :ok,
      do: {n + count, odd},
      else: slot(row, queue, stop, n + count, Map.update(odd, last, 1, &(&1 + 1)))
  end
end

:logger.set_primary_config(:level, :none)
{:ok, _} = Task.Supervisor.start_link(name: Sup)

IO.puts(
  "Elixir #{System.version()}, OTP #{System.otp_release()}, #{System.schedulers_online()} schedulers"
)

for row <- Enum.map(rows, &String.to_atom/1), queue <- [:on_heap, :off_heap] do
  stop = System.monotonic_time(:millisecond) + seconds * 1000
  slots = for _ <- 1..8, do: Task.async(fn -> Late.slot(row, queue, stop, 0, %{}) end)
  results = Task.await_many(slots, :infinity)
  streams = Enum.sum(Enum.map(results, &elem(&1, 0)))
  odd = Enum.reduce(results, %{}, fn {_, o}, a -> Map.merge(a, o, fn _, x, y -> x + y end) end)
  IO.puts("#{row}, #{queue}: #{streams} streams, odd: #{inspect(odd)}")
end
