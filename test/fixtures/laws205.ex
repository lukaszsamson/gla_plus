defmodule Fix.Leaves205 do
  # A server asked by hand: it answers a request in its turn, whether or not
  # somebody still waits.
  use GenServer
  alias GlaPlus.Operation

  # (delay: milliseconds it takes on the BEAM)
  def init(delay), do: {:ok, delay}

  def handle_info({:ask, to, ref}, delay) do
    if delay > 0, do: Process.sleep(delay)
    send(to, {ref, :answer})
    {:noreply, delay}
  end

  # A question with a time limit. When the time is up the answer can still
  # come. Mended, it comes to an alias that is no longer one.
  def ask(server, mended?) do
    Operation.run(:ask, fn -> question(server, mended?, 0) end)
  end

  def question(server, false, limit) do
    ref = make_ref()
    send(server, {:ask, self(), ref})

    receive do
      {^ref, answer} -> answer
    after
      limit -> :gave_up
    end
  end

  def question(server, true, limit) do
    ref = Process.monitor(server, alias: :demonitor)
    send(server, {:ask, ref, ref})

    receive do
      {^ref, answer} ->
        Process.demonitor(ref, [:flush])
        answer
    after
      limit ->
        Process.demonitor(ref, [:flush])

        receive do
          {^ref, answer} -> answer
        after
          0 -> :gave_up
        end
    end
  end

  # A deadline as a message of the process's own. The timer can fire between
  # the answer and the cancellation.
  def deadline(server, mended?) do
    Operation.run(:deadline, fn ->
      ref = make_ref()
      timer = Process.send_after(self(), :deadline, 1)
      send(server, {:ask, self(), ref})

      receive do
        {^ref, answer} ->
          if Process.cancel_timer(timer) == false and mended? do
            receive do
              :deadline -> :ok
            end
          end

          answer
      end
    end)
  end

  # One operation for every kind of thing, which it leaves or gives back.
  # The process has a monitor and a table from before.
  def every(server, mended?) do
    Process.monitor(server)
    :ets.new(:before, [])

    for kind <- [:monitors, :aliases, :timers, :links, :tables, :names],
        do: Operation.run({kind, :one}, fn -> leave(kind, server, mended?) end)

    raised =
      try do
        Operation.run(:raises, fn ->
          leave(:monitors, server, mended?)
          raise ArgumentError
        end)
      rescue
        ArgumentError -> :raised
      end

    Process.monitor(server)
    raised
  end

  defp leave(:monitors, server, mended?) do
    ref = Process.monitor(server)
    if mended?, do: Process.demonitor(ref, [:flush])
  end

  defp leave(:aliases, _server, mended?) do
    ref = Process.alias()
    if mended?, do: Process.unalias(ref)
  end

  defp leave(:timers, _server, mended?) do
    timer = Process.send_after(self(), :never, 5_000)
    if mended? and Process.cancel_timer(timer) == false, do: receive(do: (:never -> :ok))
  end

  defp leave(:links, server, mended?) do
    Process.link(server)
    if mended?, do: Process.unlink(server)
  end

  defp leave(:tables, _server, mended?) do
    table = :ets.new(:inside, [])
    if mended?, do: :ets.delete(table)
  end

  defp leave(:names, server, mended?) do
    Process.register(server, :fix205_name)
    if mended?, do: Process.unregister(:fix205_name)
  end

  # A helper that the operation starts; it is told to stop when the operation
  # is over (mended: it has stopped by then).
  def helper(mended?) do
    Operation.run(:helper, fn ->
      {pid, ref} = spawn_monitor(fn -> receive do: (:stop -> Process.sleep(1)) end)
      send(pid, :stop)

      if mended?,
        do: receive(do: ({:DOWN, ^ref, _, _, _} -> :ok)),
        else: Process.demonitor(ref, [:flush])

      pid
    end)
  end

  # n workers, of which the process keeps the first.
  def hire(n) do
    [kept | _] =
      for _ <- 1..n do
        Operation.run(:hire, fn -> spawn(fn -> receive do: (:never -> :ok) end) end)
      end

    kept
  end

  def kept(view) do
    case view.result.alice do
      {:ok, pid} -> [pid]
      _ -> []
    end
  end
end

defmodule Fix.Routes205 do
  # Two owners of the name :fix205_owner, one after the other. Each answers
  # who it is.
  use GenServer
  alias GlaPlus.Operation

  def init(who), do: {:ok, who}
  def handle_call(:who, _from, who), do: {:reply, who, who}

  # The second request goes where the first one went (stale), or looks the
  # name up again.
  # (wait?: the name is handed over between the two)
  def client(again?, wait?) do
    boss = receive do: ({:go, pid} -> pid)

    {pid, first} =
      Operation.run({:ask, :fix205_owner}, fn ->
        pid = Process.whereis(:fix205_owner)
        {pid, who(pid)}
      end)

    if wait? do
      send(boss, :asked)
      receive do: (:moved -> :ok)
    end

    second =
      Operation.run({:ask, :fix205_owner}, fn ->
        who(if again?, do: Process.whereis(:fix205_owner), else: pid)
      end)

    {first, second}
  end

  defp who(nil), do: :nobody

  defp who(pid) do
    GenServer.call(pid, :who)
  catch
    :exit, _ -> :lost
  end

  # The name goes to the other process; the first one is only without a name
  # (:leave, and with :drop nobody gets it) or is killed.
  def hand_over(old, new, how, client, wait?) do
    Process.register(old, :fix205_owner)
    send(client, {:go, self()})
    if wait?, do: receive(do: (:asked -> :ok))

    case how do
      how when how in [:leave, :drop] ->
        Process.unregister(:fix205_owner)

      :kill ->
        ref = Process.monitor(old)
        Process.exit(old, :kill)
        receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    end

    if how != :drop, do: Process.register(new, :fix205_owner)
    send(client, :moved)
  end

  # A request that was sent before the change is in the mailbox of the old
  # owner after it.
  def in_flight(view),
    do: view.messages.ownera != [] and owners(view) == [{:fix205_owner, view.pids.ownerb}]

  def owners(view) do
    case view.names do
      %{fix205_owner: pid} -> [{:fix205_owner, pid}]
      _ -> []
    end
  end

  def no_owners(_view), do: :none
end
