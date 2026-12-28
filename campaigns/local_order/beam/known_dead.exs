# elixir known_dead.exs [SECONDS_PER_ROW]   (default 30)
#
# The caller has the :DOWN of a child that it monitored in time, and asks the
# child's supervisor. The child signals its links before its monitors, so its
# :EXIT was sent to the supervisor before the caller could know; but the :EXIT
# is the child's and the request is the caller's.
#   refused: DynamicSupervisor, max_children: 1: start_child/2 says
#            :max_children, with no child alive
#   listed:  DynamicSupervisor.which_children/1 has the dead pid
#   listed_otp: the same for Supervisor.which_children/1 (a temporary child)
# The supervisor has message_queue_data: :on_heap (the default) or :off_heap,
# and 64 other processes send it signals that leave no message. Counted:
# rounds, and those with the odd answer.
seconds = String.to_integer(List.first(System.argv()) || "30")

defmodule KnownDead do
  def child, do: {:ok, spawn_link(fn -> receive(do: (:end -> :ok)) end)}

  def spec,
    do: %{id: :child, start: {__MODULE__, :child, []}, restart: :temporary}

  def init(:dynamic), do: DynamicSupervisor.init(strategy: :one_for_one, max_children: 1)
  def init(:static), do: Supervisor.init([], strategy: :one_for_one, max_restarts: 0)

  def start(kind, queue) do
    {behaviour, arg} =
      if kind == :listed_otp, do: {:supervisor, :static}, else: {DynamicSupervisor, :dynamic}

    # (gen_server's own start options: Supervisor has none for the mailbox)
    init = if behaviour == :supervisor, do: {:self, __MODULE__, arg}, else: {__MODULE__, arg, nil}
    opts = [spawn_opt: [message_queue_data: queue]]
    {:ok, sup} = :gen_server.start_link(behaviour, init, opts)
    sup
  end

  def once(kind, sup) do
    module = if kind == :listed_otp, do: Supervisor, else: DynamicSupervisor
    {:ok, pid} = module.start_child(sup, spec())
    ref = Process.monitor(pid)
    send(pid, :end)

    receive do
      {:DOWN, ^ref, _, _, :normal} ->
        odd = odd?(kind, module, sup, pid)
        settle(module, sup)
        if odd, do: :odd, else: :as_expected

      {:DOWN, ^ref, _, _, :noproc} ->
        settle(module, sup)
        :too_late
    end
  end

  defp odd?(:refused, module, sup, _) do
    case module.start_child(sup, spec()) do
      {:error, :max_children} ->
        true

      {:ok, second} ->
        :ok = module.terminate_child(sup, second)
        false
    end
  end

  defp odd?(_, module, sup, pid),
    do: Enum.any?(module.which_children(sup), &(elem(&1, 1) == pid))

  # until the supervisor has heard of it
  defp settle(module, sup),
    do: if(module.which_children(sup) != [], do: settle(module, sup), else: :ok)

  def loop(kind, sup, stop, acc) do
    if System.monotonic_time(:millisecond) > stop do
      acc
    else
      seen = once(kind, sup)
      loop(kind, sup, stop, Map.update(acc, seen, 1, &(&1 + 1)))
    end
  end

  # Process.info/2 waits until pid has seen what was sent before it
  def noise(pid) do
    for _ <- 1..5, do: Process.demonitor(Process.monitor(pid), [:flush])
    if Process.info(pid, :status), do: noise(pid)
  end
end

:logger.set_primary_config(:level, :none)

IO.puts(
  "Elixir #{System.version()}, OTP #{System.otp_release()}, #{System.schedulers_online()} schedulers"
)

for kind <- [:refused, :listed, :listed_otp], queue <- [:on_heap, :off_heap] do
  sup = KnownDead.start(kind, queue)
  for _ <- 1..64, do: spawn(fn -> KnownDead.noise(sup) end)
  stop = System.monotonic_time(:millisecond) + seconds * 1000
  IO.puts("#{kind}, #{queue}: #{inspect(KnownDead.loop(kind, sup, stop, %{}))}")
  GenServer.stop(sup)
end
