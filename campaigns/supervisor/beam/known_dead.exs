# elixir known_dead.exs [N]   (default 50000)
#
# A process knows that a temporary child has ended and asks the supervisor,
# whose own :EXIT may still be on its way: does which_children/1 list the dead
# child, does count_children/1 count a spec, does it count it as active?
#   down     the process monitored the child before its end and has the :DOWN
#   whereis  the child's name is free again
#   noproc   a monitor asked for after that says :noproc
n = String.to_integer(List.first(System.argv()) || "50000")

defmodule Dead do
  def init(arg), do: {:ok, arg}

  def child do
    pid =
      spawn_link(fn ->
        Process.register(self(), :the_child)
        receive do: (:stop -> :ok)
      end)

    {:ok, pid}
  end

  def round(sup, how, question) do
    spec = %{id: :w, start: {__MODULE__, :child, []}, restart: :temporary}
    {:ok, pid} = Supervisor.start_child(sup, spec)
    named(pid)
    known(how, pid)

    seen =
      case question do
        :which -> Supervisor.which_children(sup) != []
        :specs -> Supervisor.count_children(sup).specs == 1
        :active -> Supervisor.count_children(sup).active == 1
      end

    gone(sup)
    seen
  end

  defp named(pid), do: if(Process.whereis(:the_child) != pid, do: named(pid))
  defp unnamed, do: if(Process.whereis(:the_child) != nil, do: unnamed())
  defp gone(sup), do: if(Supervisor.which_children(sup) != [], do: gone(sup))

  defp known(:down, pid) do
    ref = Process.monitor(pid)
    send(pid, :stop)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
  end

  defp known(:whereis, pid) do
    send(pid, :stop)
    unnamed()
  end

  defp known(:noproc, pid) do
    known(:whereis, pid)
    ref = Process.monitor(pid)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
  end
end

:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{:erlang.system_info(:otp_release)}, #{n} rounds a row")
{:ok, sup} = :supervisor.start_link(Dead, {%{}, []})

for how <- [:down, :whereis, :noproc], question <- [:which, :specs, :active] do
  seen = Enum.count(1..n, fn _ -> Dead.round(sup, how, question) end)
  IO.puts("#{how}, #{question}: still there in #{seen}")
end
