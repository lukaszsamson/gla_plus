# elixir last_words.exs [SECONDS_PER_ROW [CALLERS]]   (default 60, 1)
#
# A child tells the caller something as it stops; the caller stops the
# supervisor and then looks into its mailbox without waiting. Is the child's
# last message there? The message is sent before the child ends, the
# supervisor ends after the child, and the caller goes on after the supervisor's
# DOWN: but child and supervisor are two senders.
#   task:  Supervisor.stop/1 of a Task.Supervisor (the scenario `shutdown` of
#          campaigns/task_supervisor/)
#   plain: the same three signals without a supervisor, to have more rounds
#   order: as plain, but the caller takes whichever of the message and the
#          DOWN is first in its mailbox
# More schedulers than cores make the BEAM's overtaking far more frequent:
#   elixir --erl "+S 64:64" last_words.exs 60
{seconds, callers} =
  case Enum.map(System.argv(), &String.to_integer/1) do
    [] -> {60, 1}
    [s] -> {s, 1}
    [s, c] -> {s, c}
  end

defmodule LastWords do
  def once(:task) do
    me = self()
    {:ok, sup} = Task.Supervisor.start_link()

    {:ok, worker} =
      Task.Supervisor.start_child(
        sup,
        fn ->
          Process.flag(:trap_exit, true)
          send(me, {:ready, self()})
          receive do: ({:EXIT, ^sup, :shutdown} -> send(me, {:cleaned, self()}))
        end,
        shutdown: :infinity
      )

    receive do: ({:ready, ^worker} -> :ok)
    :ok = Supervisor.stop(sup)
    look(worker)
  end

  # the first process sends and ends, the second one hears of it and ends
  def once(:plain) do
    {second, ref} = two()
    receive do: ({:DOWN, ^ref, _, ^second, {:first, first}} -> look(first))
  end

  # the same, and what counts is which of the two is first in the mailbox
  def once(:order) do
    {second, ref} = two()

    receive do
      {:DOWN, ^ref, _, ^second, {:first, first}} ->
        receive do: ({:cleaned, ^first} -> :overtaken)

      {:cleaned, first} ->
        receive do: ({:DOWN, ^ref, _, ^second, {:first, ^first}} -> :in_order)
    end
  end

  defp two do
    me = self()

    {second, ref} =
      spawn_monitor(fn ->
        {first, ref} = spawn_monitor(fn -> send(me, {:cleaned, self()}) end)
        receive do: ({:DOWN, ^ref, _, _, _} -> exit({:first, first}))
      end)

    {second, ref}
  end

  defp look(pid) do
    receive do
      {:cleaned, ^pid} -> :there
    after
      0 ->
        receive do
          {:cleaned, ^pid} -> :late
        after
          1000 -> :lost
        end
    end
  end

  def loop(row, stop, acc) do
    if System.monotonic_time(:millisecond) > stop do
      acc
    else
      seen = once(row)
      loop(row, stop, Map.update(acc, seen, 1, &(&1 + 1)))
    end
  end

  # Other senders: they make the BEAM use the 64 parallel buffers of an
  # off_heap mailbox, and they are the pressure on the schedulers. An exit
  # signal with the reason :normal leaves no trace; Process.info/2 waits until
  # pid has seen what was sent before it.
  def noise(pid) do
    for _ <- 1..5, do: Process.exit(pid, :normal)
    if Process.info(pid, :status), do: noise(pid)
  end
end

IO.puts(
  "Elixir #{System.version()}, OTP #{System.otp_release()}, #{System.schedulers_online()} schedulers"
)

for row <- [:task, :plain, :order], queue <- [:on_heap, :off_heap] do
  me = self()
  stop = System.monotonic_time(:millisecond) + seconds * 1000

  for _ <- 1..callers do
    pid =
      :erlang.spawn_opt(fn -> send(me, {:counts, LastWords.loop(row, stop, %{})}) end,
        message_queue_data: queue
      )

    for _ <- 1..64, do: spawn(fn -> LastWords.noise(pid) end)
  end

  counts =
    Enum.reduce(1..callers, %{}, fn _, acc ->
      receive do: ({:counts, c} -> Map.merge(acc, c, fn _, a, b -> a + b end))
    end)

  IO.puts("#{row}, #{queue}: #{inspect(counts)}")
end
