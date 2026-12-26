# elixir stray_timer.exs [N]   (default 20000)
#
# Elixir 1.19: terminate_child/2 of a child that ends just as its shutdown
# time is up. The timer has fired and its message is on its way when
# wait_children/4 cancels it and looks once for the message. The message comes
# later: as an "unexpected message" of the supervisor, or, if the next
# terminate_child/2 is running, as a timer nobody knows (Map.fetch!/2 raises,
# the supervisor crashes). 1.20 waits for the message.
n = String.to_integer(List.first(System.argv()) || "20000")

defmodule Stray do
  def child(us) do
    pid =
      spawn_link(fn ->
        Process.flag(:trap_exit, true)

        receive do
          {:EXIT, _, _} -> until(System.monotonic_time(:microsecond) + us)
        end
      end)

    {:ok, pid}
  end

  defp until(t), do: if(System.monotonic_time(:microsecond) < t, do: until(t))

  # two children, one terminated after the other; 1 ms each
  def two(sup) do
    pids =
      for _ <- 1..2 do
        us = 800 + :rand.uniform(1200)
        spec = %{id: :w, start: {__MODULE__, :child, [us]}, shutdown: 1, restart: :temporary}
        {:ok, pid} = DynamicSupervisor.start_child(sup, spec)
        pid
      end

    # (the child has to be trapping exits by then)
    Process.sleep(1)
    for pid <- pids, do: DynamicSupervisor.terminate_child(sup, pid)
    :ok
  catch
    :exit, {{{:badkey, _}, _}, _} -> :supervisor_crashed_badkey
    :exit, {{%KeyError{}, _}, _} -> :supervisor_crashed_badkey
    :exit, other -> {:exit, other}
  end

  def log(%{msg: {:report, %{label: {DynamicSupervisor, :unexpected_msg}}}}, %{config: c}),
    do: :counters.add(c.counter, 1, 1)

  def log(_, _), do: :ok

  def worker(n) do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    Process.unlink(sup)

    Enum.reduce(1..n, {sup, %{}}, fn _, {sup, acc} ->
      r = two(sup)

      sup =
        if r == :ok do
          sup
        else
          {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
          Process.unlink(sup)
          sup
        end

      {sup, Map.update(acc, r, 1, &(&1 + 1))}
    end)
    |> elem(1)
  end
end

:ok = :logger.remove_handler(:default)
counter = :counters.new(1, [])
:ok = :logger.add_handler(:here, Stray, %{level: :all, config: %{counter: counter}})
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")

1..8
|> Task.async_stream(fn _ -> Stray.worker(div(n, 8)) end, max_concurrency: 8, timeout: :infinity)
|> Enum.reduce(%{}, fn {:ok, m}, acc -> Map.merge(acc, m, fn _, a, b -> a + b end) end)
|> IO.inspect(label: "rounds")

IO.puts("unexpected messages logged by the supervisors: #{:counters.get(counter, 1)}")
