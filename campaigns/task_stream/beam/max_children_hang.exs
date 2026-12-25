# elixir max_children_hang.exs [STREAMS]   (default 20000)
#
# A Task.Supervisor with max_children: 1 and a stream that wants two tasks at
# once. The documentation of the raise says "reached the maximum number of
# tasks". If the first task ends between the refusal of the second and the
# caller's stop, the stream's monitor process (stream_waiting_for_stop_loop)
# throws the first task's :DOWN away and then, asked to stop, waits for it
# for ever; so does the caller. If the caller is then killed, the helper stays.
#
# Each stream runs in a caller of its own, which gets a second to answer.
streams = String.to_integer(List.first(System.argv()) || "20000")

defmodule Hang do
  def one(work) do
    {:ok, sup} = Task.Supervisor.start_link(max_children: 1)
    me = self()

    {pid, ref} =
      spawn_monitor(fn ->
        r =
          try do
            sup
            |> Task.Supervisor.async_stream_nolink([1, 2], fn _ -> work(work) end,
              max_concurrency: 2,
              timeout: 100
            )
            |> Enum.to_list()

            :both_ran
          rescue
            _ in RuntimeError -> :raised
          end

        send(me, {self(), r})
      end)

    out =
      receive do
        {^pid, r} -> r
        {:DOWN, ^ref, _, _, reason} -> {:exit, reason}
      after
        1000 ->
          {:links, links} = Process.info(pid, :links)

          where =
            for p <- [pid | links], do: elem(Process.info(p, :current_function), 1)

          # the helper traps exits by now, and does not end with its caller
          Process.exit(pid, :kill)
          Process.sleep(100)
          left = Enum.count(links, &Process.alive?/1)
          {:hangs_in, where, left}
      end

    Process.demonitor(ref, [:flush])
    Supervisor.stop(sup)
    out
  end

  def work(0), do: :ok
  def work(n), do: work(n - 1)
end

:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")
stop = System.monotonic_time(:millisecond) + 60_000

for spin <- [0, 100, 1000] do
  1..streams//1
  |> Enum.reduce_while(%{}, fn _, acc ->
    if System.monotonic_time(:millisecond) > stop or hd([acc[:hangs] || 0]) >= 10 do
      {:halt, acc}
    else
      case Hang.one(spin) do
        {:hangs_in, w, left} ->
          {:cont,
           acc
           |> Map.update(:hangs, 1, &(&1 + 1))
           |> Map.update(:helpers_left_after_the_caller_was_killed, left, &(&1 + left))
           |> Map.put(:in, w)}

        o ->
          {:cont, Map.update(acc, o, 1, &(&1 + 1))}
      end
    end
  end)
  |> IO.inspect(label: "task spins #{spin} times")
end
