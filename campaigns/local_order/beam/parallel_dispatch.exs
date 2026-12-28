# elixir parallel_dispatch.exs [SECONDS_PER_ROW]   (default 60)
#
# Registry.dispatch/4 with parallel: true and two partitions. The callback for
# the first partition tells the caller :old and makes the process of the other
# partition go on, so that the callback there tells the caller :new after
# :old was sent. Two tasks are two senders: which of the two messages is first
# in the caller's mailbox? (The handoff of campaigns/registry/dispatch.exs, with
# a barrier between the two callbacks in place of the second registration.)
seconds = String.to_integer(List.first(System.argv()) || "60")

defmodule ParallelDispatch do
  # a subscriber that lives in the wanted partition
  def subscriber(bucket) do
    me = self()

    pid =
      spawn(fn ->
        if :erlang.phash2(self(), 2) == bucket do
          {:ok, _} = Registry.register(Index, :topic, bucket)
          send(me, {:registered, self()})
          Process.sleep(:infinity)
        else
          send(me, {:not_me, self()})
        end
      end)

    receive do
      {:registered, ^pid} -> pid
      {:not_me, ^pid} -> subscriber(bucket)
    end
  end

  def once do
    me = self()
    gate = :atomics.new(1, [])

    :ok =
      Registry.dispatch(
        Index,
        :topic,
        fn
          [{_, 0}] ->
            send(me, :old)
            :atomics.put(gate, 1, 1)

          [{_, 1}] ->
            wait(gate)
            send(me, :new)
        end,
        parallel: true
      )

    first = receive(do: (m when m in [:old, :new] -> m))
    receive(do: (m when m in [:old, :new] -> m))
    if first == :old, do: :in_order, else: :overtaken
  end

  defp wait(gate), do: if(:atomics.get(gate, 1) == 0, do: wait(gate))

  def loop(stop, acc) do
    if System.monotonic_time(:millisecond) > stop,
      do: acc,
      else: loop(stop, Map.update(acc, once(), 1, &(&1 + 1)))
  end

  # signals that leave no trace; Process.info/2 waits until pid has seen what
  # was sent before it
  def noise(pid) do
    for _ <- 1..5, do: Process.exit(pid, :normal)
    if Process.info(pid, :status), do: noise(pid)
  end
end

IO.puts(
  "Elixir #{System.version()}, OTP #{System.otp_release()}, #{System.schedulers_online()} schedulers"
)

{:ok, _} = Registry.start_link(keys: :duplicate, name: Index, partitions: 2)
for bucket <- [0, 1], do: ParallelDispatch.subscriber(bucket)

for queue <- [:on_heap, :off_heap] do
  me = self()
  stop = System.monotonic_time(:millisecond) + seconds * 1000

  pid =
    :erlang.spawn_opt(fn -> send(me, {:counts, ParallelDispatch.loop(stop, %{})}) end,
      message_queue_data: queue
    )

  for _ <- 1..64, do: spawn(fn -> ParallelDispatch.noise(pid) end)
  receive do: ({:counts, c} -> IO.puts("#{queue}: #{inspect(c)}"))
end
