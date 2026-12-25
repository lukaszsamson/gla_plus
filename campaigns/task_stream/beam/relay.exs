# elixir relay.exs [SECONDS]   (default 20)
# gaps/relay.exs on the BEAM: does c1 see :relayed before :direct?
seconds = String.to_integer(List.first(System.argv()) || "20")

defmodule Relay do
  def one(me) do
    relay = spawn(fn -> receive(do: ({:relay, m} -> send(me, m))) end)

    spawn(fn ->
      send(me, :direct)
      send(relay, {:relay, :relayed})
    end)

    first = next()
    _ = next()
    first
  end

  defp next, do: receive(do: (m when m in [:direct, :relayed] -> m))

  def loop(stop, acc) do
    if System.monotonic_time(:millisecond) > stop do
      acc
    else
      first = one(self())
      flush()
      loop(stop, Map.update(acc, first, 1, &(&1 + 1)))
    end
  end

  defp flush do
    receive do
      :noise -> flush()
    after
      0 -> :ok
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
end

IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")

for queue <- [:on_heap, :off_heap] do
  me = self()
  stop = System.monotonic_time(:millisecond) + seconds * 500

  pid =
    :erlang.spawn_opt(fn -> send(me, {:first, Relay.loop(stop, %{})}) end,
      message_queue_data: queue
    )

  for _ <- 1..4, do: spawn(fn -> Relay.noise(pid) end)
  receive(do: ({:first, counts} -> IO.puts("#{queue}: first to arrive: #{inspect(counts)}")))
end
