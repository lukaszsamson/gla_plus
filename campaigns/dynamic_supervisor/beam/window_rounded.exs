# elixir window_rounded.exs [N]   (default 100)
#
# max_restarts: 1, max_seconds: 1, and two crashes of a permanent child with a
# pause between them. The supervisor counts whole seconds (monotonic_time(1))
# and compares with <=, so crashes up to almost two seconds apart can count
# as one second. The same for OTP's supervisor, for comparison.
n = String.to_integer(List.first(System.argv()) || "100")

defmodule Window do
  def child, do: {:ok, spawn_link(fn -> receive(do: (:end -> exit(:boom))) end)}
  def init(flags), do: {:ok, flags}

  def one(kind, ms) do
    Process.flag(:trap_exit, true)
    Process.sleep(:rand.uniform(1000))
    spec = %{id: :w, start: {__MODULE__, :child, []}, restart: :permanent}

    {mod, sup} =
      case kind do
        :dynamic ->
          {:ok, sup} = DynamicSupervisor.start_link(max_restarts: 1, max_seconds: 1)
          {:ok, _} = DynamicSupervisor.start_child(sup, spec)
          {DynamicSupervisor, sup}

        :otp ->
          {:ok, sup} =
            :supervisor.start_link(__MODULE__, {%{intensity: 1, period: 1}, [spec]})

          {Supervisor, sup}
      end

    crash(mod, sup)
    Process.sleep(ms)
    crash(mod, sup)

    receive do
      {:EXIT, ^sup, :shutdown} -> :gave_up
    after
      200 -> :restarted
    end
  end

  defp crash(mod, sup) do
    [{_, pid, _, _}] = mod.which_children(sup)
    send(pid, :end)
  end
end

:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")

for kind <- [:dynamic, :otp], ms <- [900, 1200, 1500, 1800, 2100] do
  1..n
  |> Task.async_stream(fn _ -> Window.one(kind, ms) end, max_concurrency: n, timeout: 20_000)
  |> Enum.frequencies_by(fn {:ok, r} -> r end)
  |> IO.inspect(label: "#{kind}, crashes #{ms} ms apart")
end
