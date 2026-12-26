# elixir reason_lost.exs [N]   (default 100000)
#
# A child ends by itself with :boom just as terminate_child/2 is called. What
# does the supervisor log? Before 1.21 the reason can be :noproc.
n = String.to_integer(List.first(System.argv()) || "100000")

defmodule Reason do
  def child, do: {:ok, spawn_link(fn -> receive(do: (:end -> exit(:boom))) end)}

  # the logger handler: runs in the supervisor
  def log(%{msg: {:report, %{report: report}}}, %{config: %{to: to}}),
    do: send(to, {:reason, report[:errorContext], report[:reason]})

  def log(_, _), do: :ok

  def one(sup, spin) do
    spec = %{id: :w, start: {__MODULE__, :child, []}, restart: :temporary}
    {:ok, pid} = DynamicSupervisor.start_child(sup, spec)
    send(pid, :end)
    spin(spin)
    DynamicSupervisor.terminate_child(sup, pid)
    DynamicSupervisor.count_children(sup)

    receive do
      {:reason, context, reason} -> {context, reason}
    after
      0 -> :no_report
    end
  end

  def spin(0), do: :ok
  def spin(n), do: spin(n - 1)
end

:ok = :logger.remove_handler(:default)
# (supervisor reports are shown with config :logger, handle_sasl_reports: true;
# this filter drops them otherwise)
:ok = :logger.remove_primary_filter(:logger_translator)
:ok = :logger.add_handler(:here, Reason, %{level: :all, config: %{to: self()}})
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")
{:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
# (the logger's own limits are those of the default handler, removed above)

for spin <- [0, 100, 1000] do
  1..n
  |> Enum.frequencies_by(fn _ -> Reason.one(sup, spin) end)
  |> IO.inspect(label: "spin #{spin}")
end
