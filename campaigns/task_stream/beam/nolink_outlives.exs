# elixir nolink_outlives.exs [RUNS]   (default 100)
#
# Task.Supervisor.async_stream_nolink with timeout: 100, on_timeout:
# :kill_task. What becomes of a running task when
#   owner:  the process that enumerates the stream is killed
#   helper: the stream's helper process (the caller's only link) is killed
# with async_stream (linked) beside it.
runs = String.to_integer(List.first(System.argv()) || "100")
:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")
{:ok, sup} = Task.Supervisor.start_link()

for kind <- [:async_stream, :async_stream_nolink], victim <- [:owner, :helper] do
  tasks =
    for _ <- 1..runs do
      me = self()

      {owner, ref} =
        spawn_monitor(fn ->
          apply(Task.Supervisor, kind, [
            sup,
            [1],
            fn _ ->
              send(me, {:task, self()})
              Process.sleep(:infinity)
            end,
            [timeout: 100, on_timeout: :kill_task]
          ])
          |> Enum.to_list()
        end)

      task = receive(do: ({:task, pid} -> pid))
      {:links, [helper]} = Process.info(owner, :links)
      Process.exit(if(victim == :owner, do: owner, else: helper), :kill)
      receive(do: ({:DOWN, ^ref, _, _, _} -> task))
    end

  Process.sleep(500)
  alive = Enum.filter(tasks, &Process.alive?/1)
  Enum.each(alive, &Process.exit(&1, :kill))
  IO.puts("#{kind}, #{victim} killed: #{length(alive)} of #{runs} tasks alive 500 ms later")
end
