# elixir streams.exs [SECONDS_PER_ROW [ROW ...]]   (default 60, all rows)
#
# Task streams whose tasks all return their element, in a caller with
# message_queue_data: :off_heap, to which 64 other processes send signals that
# leave no trace (exit signals with the reason :normal; the mailbox has 64
# parallel buffers then, by sender). A task's reply comes from the task, and
# what became of the task from the stream's helper: two senders.
#   linked, nolink:  Enum.to_list(async_stream / async_stream_nolink)
#   take, take_nolink: Enum.take(1)
#   timeout0: nolink, timeout: 0, on_timeout: :kill_task
# Counted: streams, and the odd outcomes among them:
#   {:exit, :normal}  for an element whose task returned
#   MatchError        raised out of the stream
#   stray             a message of the stream in the mailbox after its end
# More schedulers than cores: elixir --erl "+S 64:64" streams.exs 60
{seconds, rows} =
  case System.argv() do
    [] -> {60, []}
    [s | rows] -> {String.to_integer(s), rows}
  end

rows = if rows == [], do: ~w(linked nolink take take_nolink timeout0), else: rows

defmodule Streams do
  def id(x), do: x

  def stream(row) when row in [:linked, :take],
    do: Task.async_stream(1..3, Streams, :id, [], max_concurrency: 2)

  def stream(:timeout0) do
    Task.Supervisor.async_stream_nolink(Sup, 1..3, Streams, :id, [],
      max_concurrency: 2,
      timeout: 0,
      on_timeout: :kill_task
    )
  end

  def stream(_),
    do: Task.Supervisor.async_stream_nolink(Sup, 1..3, Streams, :id, [], max_concurrency: 2)

  def once(row) do
    if(row in [:take, :take_nolink],
      do: Enum.take(stream(row), 1),
      else: Enum.to_list(stream(row))
    )
    |> Enum.reject(&(match?({:ok, _}, &1) or &1 == {:exit, :timeout}))
    |> Enum.uniq()
  rescue
    MatchError -> [MatchError]
  end

  # a caller ends at its first odd outcome, and a fresh one takes its place
  def caller(row, stop, n) do
    if System.monotonic_time(:millisecond) > stop do
      {n, []}
    else
      case once(row) do
        [] -> if stray?(), do: {n + 1, [:stray]}, else: caller(row, stop, n + 1)
        odd -> {n + 1, odd}
      end
    end
  end

  # what is there once the stream has returned; a marker sent by way of another
  # process gives late ones some time
  defp stray? do
    me = self()
    spawn(fn -> send(me, :marker) end)
    receive(do: (m -> m != :marker))
  end

  def callers(row, queue, stop, counts) do
    me = self()

    pid =
      :erlang.spawn_opt(
        fn ->
          # (the buffers come with the contention)
          Process.sleep(50)
          send(me, {:over, caller(row, stop, 0)})
        end,
        message_queue_data: queue
      )

    for _ <- 1..64, do: spawn(fn -> noise(pid) end)
    {n, odd} = receive(do: ({:over, r} -> r))
    counts = Map.update(counts, :streams, n, &(&1 + n))

    if odd == [],
      do: counts,
      else: callers(row, queue, stop, Enum.reduce(odd, counts, &add/2))
  end

  defp add(odd, counts), do: Map.update(counts, odd, 1, &(&1 + 1))

  # Process.info/2 waits until pid has seen what was sent before it
  def noise(pid) do
    for _ <- 1..5, do: Process.exit(pid, :normal)
    if Process.info(pid, :status), do: noise(pid)
  end
end

:logger.set_primary_config(:level, :none)
{:ok, _} = Task.Supervisor.start_link(name: Sup)

IO.puts(
  "Elixir #{System.version()}, OTP #{System.otp_release()}, #{System.schedulers_online()} schedulers"
)

for row <- Enum.map(rows, &String.to_atom/1), queue <- [:on_heap, :off_heap] do
  stop = System.monotonic_time(:millisecond) + seconds * 1000
  IO.puts("#{row}, #{queue}: #{inspect(Streams.callers(row, queue, stop, %{}))}")
end
