# elixir suspended_owner_ends.exs [RUNS]   (default 100)
#
# A process suspends an async_stream (as Stream.zip/2 or a step by step
# reduction does), never comes back to it and ends. The helper process
# passes the reason on; for a task :normal is no reason to end. Its
# timeout is not enforced any more either: the helper had the timer.
runs = String.to_integer(List.first(System.argv()) || "100")
:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")

for reason <- [:normal, :shutdown] do
  tasks =
    for _ <- 1..runs do
      me = self()

      {_, ref} =
        spawn_monitor(fn ->
          {:suspended, _, _} =
            [1, 2]
            |> Task.async_stream(
              fn x ->
                if x == 2 do
                  send(me, {:task, self()})
                  Process.sleep(:infinity)
                end
              end,
              max_concurrency: 2,
              timeout: 100
            )
            |> Enumerable.reduce({:cont, []}, fn x, acc -> {:suspend, [x | acc]} end)

          Process.sleep(10)
          exit(reason)
        end)

      task = receive(do: ({:task, pid} -> pid))
      receive(do: ({:DOWN, ^ref, _, _, ^reason} -> task))
    end

  Process.sleep(500)
  alive = Enum.filter(tasks, &Process.alive?/1)
  Enum.each(alive, &Process.exit(&1, :kill))

  IO.puts(
    "caller ended with #{inspect(reason)}: #{length(alive)} of #{runs} tasks " <>
      "(timeout: 100) alive 500 ms later"
  )
end
