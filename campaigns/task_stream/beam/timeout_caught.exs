# elixir timeout_caught.exs [RUNS]   (default 50)
#
# Task.async_stream with the default on_timeout: :exit, two tasks that never
# answer, in a caller that catches the exit. After the exit was caught:
#   mail:  what arrives in the caller's mailbox from the stream it left
#   links: is the stream's helper process still there, linked to the caller?
#   tasks: which tasks live 300 ms later (a third one starts with the others
#          and has its own timeout: it is killed when that is over)
# And when the caller then ends with :normal, 20 ms after the catch, with a
# task whose time is not up: does the task outlive its caller for good?
runs = String.to_integer(List.first(System.argv()) || "50")
:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")

defmodule T do
  # calls fun in a process of its own and gives its result
  def apart(fun) do
    me = self()
    {pid, ref} = spawn_monitor(fn -> send(me, {self(), fun.()}) end)
    r = receive(do: ({^pid, r} -> r))
    receive(do: ({:DOWN, ^ref, _, _, reason} -> {r, reason}))
  end

  # the second element starts `gap` ms after the first
  def stream(sink, gap) do
    [1, 2]
    |> Stream.map(fn x ->
      if x == 2, do: Process.sleep(gap)
      x
    end)
    |> Task.async_stream(
      fn _ ->
        send(sink, {:task, self()})
        Process.sleep(:infinity)
      end,
      max_concurrency: 2,
      timeout: 100
    )
    |> Enum.to_list()
  catch
    :exit, {:timeout, _} -> :caught
  end

  def tasks do
    for _ <- 1..2 do
      receive do
        {:task, pid} -> pid
      end
    end
  end
end

lives =
  for _ <- 1..runs do
    me = self()

    {r, :normal} =
      T.apart(fn ->
        :caught = T.stream(me, 30)
        Process.sleep(300)
        {:messages, mail} = Process.info(self(), :messages)
        {:links, links} = Process.info(self(), :links)
        {for(m <- mail, do: {elem(m, 0), elem(m, 2)}), length(links)}
      end)

    alive = T.tasks() |> Enum.count(&Process.alive?/1)
    {mail, helpers} = r
    {[mail: mail, helpers_left: helpers], [tasks_alive: alive]}
  end

IO.inspect(Enum.frequencies(lives), label: "caller lives on, 300 ms after the catch")

ends =
  for _ <- 1..runs do
    me = self()
    {:caught, :normal} = T.apart(fn -> T.stream(me, 50) end)
    tasks = T.tasks()
    # ten times the timeout
    Process.sleep(1000 |> div(if(runs > 20, do: 2, else: 1)))
    alive = Enum.filter(tasks, &Process.alive?/1)
    Enum.each(alive, &Process.exit(&1, :kill))
    length(alive)
  end

IO.inspect(Enum.frequencies(ends),
  label: "caller ended with :normal at once; tasks (timeout: 100) alive 500 ms later"
)
