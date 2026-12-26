# elixir window_rounded.exs [N]   (default 100)
#
# max_restarts: 1, max_seconds: 1, and two crashes of a permanent child with a
# pause between them. supervisor.erl counts whole seconds
# (monotonic_time(second)) and keeps a restart that is exactly max_seconds
# old, so crashes up to almost two seconds apart can count as within one.
n = String.to_integer(List.first(System.argv()) || "100")

defmodule Window do
  def child, do: {:ok, spawn_link(fn -> receive(do: (:end -> exit(:boom))) end)}
  def init(arg), do: {:ok, arg}

  def one(ms) do
    Process.flag(:trap_exit, true)
    Process.sleep(:rand.uniform(1000))
    child = %{id: :w, start: {__MODULE__, :child, []}}
    {:ok, sup} = :supervisor.start_link(__MODULE__, {%{intensity: 1, period: 1}, [child]})
    crash(sup)
    Process.sleep(ms)
    crash(sup)

    receive do
      {:EXIT, ^sup, :shutdown} -> :gave_up
    after
      200 -> :restarted
    end
  end

  defp crash(sup) do
    [{_, pid, _, _}] = Supervisor.which_children(sup)
    send(pid, :end)
  end
end

:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{:erlang.system_info(:otp_release)}")

for ms <- [900, 1200, 1500, 1800, 2100] do
  1..n
  |> Task.async_stream(fn _ -> Window.one(ms) end, max_concurrency: n, timeout: 20_000)
  |> Enum.frequencies_by(fn {:ok, r} -> r end)
  |> IO.inspect(label: "crashes #{ms} ms apart")
end
