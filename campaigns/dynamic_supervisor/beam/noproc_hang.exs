# elixir noproc_hang.exs [N]   (default 200)
#
# Elixir 1.21.0-rc.0: DynamicSupervisor.stop/1 can hang for ever. The
# supervisor takes a :DOWN with :noproc to mean that the child ended before it
# was monitored, and one look at its links to be good for all children. A
# child that takes its link away after that look and then ends with the reason
# :noproc is waited for without end (unlink_flush/3).
#
# The supervisor is busy starting a third child when it is asked to stop and
# child a is killed: so a is dead when it is monitored. Each supervisor gets
# two seconds. The controls change one thing each.
n = String.to_integer(List.first(System.argv()) || "200")

defmodule Hang do
  def child(kind), do: {:ok, spawn_link(__MODULE__, :work, [kind])}

  def slow_start(test) do
    send(test, {:starting, self()})
    receive do: (:continue -> child(:idle))
  end

  defp await(check) do
    unless check.() do
      Process.sleep(1)
      await(check)
    end
  end

  def work(:idle), do: Process.sleep(:infinity)

  def work({unlink?, reason, a}) do
    Process.flag(:trap_exit, true)

    receive do
      {:EXIT, sup, _} ->
        # Give the supervisor time to process the first DOWN. By the
        # time it blocks waiting for us it has taken the links snapshot.
        await(fn ->
          case Process.info(sup, [:current_function, :status]) do
            [current_function: {DynamicSupervisor, :wait_children, _}, status: :waiting] -> true
            _ -> false
          end
        end)

        if unlink?, do: Process.unlink(sup)
        if reason == :stop_dead, do: :proc_lib.stop(a), else: exit(reason)
    end
  end

  def start(sup, fun, args) do
    spec = %{id: :w, start: {__MODULE__, fun, args}, shutdown: 100, restart: :temporary}
    {:ok, pid} = DynamicSupervisor.start_child(sup, spec)
    pid
  end

  def one(kill_a?, {unlink?, reason}) do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    Process.unlink(sup)
    a = start(sup, :child, [:idle])
    b = start(sup, :child, [{unlink?, reason, a}])
    test = self()
    spawn(fn -> start(sup, :slow_start, [test]) end)
    receive do: ({:starting, ^sup} -> :ok)
    {stopper, ref} = spawn_monitor(fn -> :ok = DynamicSupervisor.stop(sup) end)

    # Queue the stop ahead of a's EXIT, then let the start complete.
    await(fn ->
      {:messages, messages} = Process.info(sup, :messages)
      Enum.any?(messages, &match?({:system, _, {:terminate, _}}, &1))
    end)

    if kill_a? do
      mon = Process.monitor(a)
      Process.exit(a, :kill)
      receive do: ({:DOWN, ^mon, :process, ^a, :killed} -> :ok)
    end

    send(sup, :continue)

    receive do
      {:DOWN, ^ref, _, _, :normal} -> :stopped
    after
      2000 ->
        {:current_function, {_, where, _}} = Process.info(sup, :current_function)
        {:messages, messages} = Process.info(sup, :messages)
        expired? = Enum.any?(messages, &match?({:timeout, _, :kill}, &1))
        b_alive? = Process.alive?(b)
        for p <- [stopper, sup], do: Process.exit(p, :kill)
        {:hangs_in, where, child_alive: b_alive?, timer_queued: expired?}
    end
  end
end

:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")

for {label, kill_a?, kind} <- [
      {"a dead, b unlinks and ends with :noproc  ", true, {true, :noproc}},
      {"a dead, b unlinks and calls proc_lib.stop", true, {true, :stop_dead}},
      {"a alive, b unlinks and ends with :noproc ", false, {true, :noproc}},
      {"a dead, b ends with :noproc              ", true, {false, :noproc}},
      {"a dead, b unlinks and ends with :shutdown", true, {true, :shutdown}}
    ] do
  1..n
  |> Task.async_stream(fn _ -> Hang.one(kill_a?, kind) end, max_concurrency: 20, timeout: 20_000)
  |> Enum.frequencies_by(fn {:ok, r} -> r end)
  |> IO.inspect(label: label)
end
