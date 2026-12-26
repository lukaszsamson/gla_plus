# elixir known_dead.exs [N]   (default 50000)
#
# A process knows that a child has ended, and asks the
# DynamicSupervisor. The supervisor's own :EXIT may still be on its way:
#   start      start_child with max_children: 1: refused, and no child alive
#   which      which_children lists the dead child
#   count      count_children counts it as active
#
# How the process knows:
#   down       it monitored the child before the end, and has the :DOWN
#   whereis    the child's name is free again (Process.whereis/1)
#   noproc     a monitor asked for after that says :noproc (as in the exit of
#              a GenServer.call)
# Children: a plain process, a GenServer, and a process with an ETS table of
# 20000 rows (N / 50 rounds).
n = String.to_integer(List.first(System.argv()) || "50000")

defmodule Dead do
  use GenServer
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)

  def init(arg) do
    Process.register(self(), :the_child)
    {:ok, arg}
  end

  def handle_info(:stop, s), do: {:stop, :normal, s}

  def plain do
    pid =
      spawn_link(fn ->
        Process.register(self(), :the_child)
        receive do: (:stop -> :ok)
      end)

    {:ok, pid}
  end

  def table do
    pid =
      spawn_link(fn ->
        Process.register(self(), :the_child)
        t = :ets.new(:t, [])
        :ets.insert(t, for(i <- 1..20_000, do: {i}))
        receive do: (:stop -> :ok)
      end)

    {:ok, pid}
  end

  defp spec(kind), do: %{id: :w, start: mfa(kind), restart: :temporary}
  defp mfa(:genserver), do: {__MODULE__, :start_link, [0]}
  defp mfa(kind), do: {__MODULE__, kind, []}

  def round(sup, question, kind, how) do
    {:ok, pid} = DynamicSupervisor.start_child(sup, spec(kind))
    named(pid)
    end_child(how, pid)
    ask(question, sup, pid)
  end

  defp end_child(:down, pid) do
    ref = Process.monitor(pid)
    send(pid, :stop)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
  end

  defp end_child(:whereis, pid) do
    send(pid, :stop)
    free()
  end

  defp end_child(:noproc, pid) do
    send(pid, :stop)
    free()
    ref = Process.monitor(pid)
    receive do: ({:DOWN, ^ref, _, _, :noproc} -> :ok)
  end

  defp named(pid), do: if(Process.whereis(:the_child) != pid, do: named(pid))
  defp free, do: if(Process.whereis(:the_child) != nil, do: free())

  defp ask(:start, sup, _) do
    case DynamicSupervisor.start_child(sup, spec(:plain)) do
      {:ok, pid} ->
        :ok = DynamicSupervisor.terminate_child(sup, pid)
        :started

      {:error, :max_children} ->
        :REFUSED
    end
  end

  defp ask(:which, sup, pid) do
    case DynamicSupervisor.which_children(sup) do
      [] -> :gone
      [{_, ^pid, _, _}] -> :DEAD_CHILD_LISTED
    end
  end

  defp ask(:count, sup, _) do
    if DynamicSupervisor.count_children(sup).active == 0, do: :gone, else: :DEAD_CHILD_ACTIVE
  end

  def run(question, kind, how, n) do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one, max_children: 1)
    Enum.frequencies_by(1..n, fn _ -> clean(sup, round(sup, question, kind, how)) end)
  end

  # the next round starts with a supervisor that has heard of the end
  defp clean(sup, r) do
    if DynamicSupervisor.count_children(sup).specs == 0, do: r, else: clean(sup, r)
  end
end

:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")

for how <- [:down, :whereis, :noproc],
    question <- [:start, :which, :count],
    kind <- [:plain, :genserver, :table] do
  label = "#{how}, #{question}, #{kind}"
  n = if kind == :table, do: div(n, 50), else: n
  IO.inspect(Dead.run(question, kind, how, n), label: label)
end
