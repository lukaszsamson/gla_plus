# Programs of review round 11 (test/step74_review11_test.exs).
defmodule Fix.R11.Ticker do
  use GenServer

  def init(n),
    do:
      (
        Process.send_after(self(), :tick, 10)
        {:ok, n}
      )

  def handle_call(:get, _from, n), do: {:reply, n, n}
  def handle_cast(:stop, n), do: {:stop, :shutdown, n}
  def handle_info(:tick, n), do: {:noreply, n + 1}
end

defmodule Fix.R11.Peer do
  use GenServer
  def init(peer), do: {:ok, peer}

  def handle_call(:go, _from, peer), do: {:reply, ask(peer, :ping), peer}
  def handle_call(:ping, _from, peer), do: {:reply, {:pong, ask(peer, :info)}, peer}
  def handle_call(:info, _from, peer), do: {:reply, :info, peer}
  def handle_info(_, s), do: {:noreply, s}

  defp ask(peer, what) do
    GenServer.call(peer, what, 100)
  catch
    :exit, {:timeout, _} -> :timed_out
  end
end

defmodule Fix.R11.Client do
  def nop(_srv), do: :ok
  def ticked(view), do: view.state.srv == 1
  def go(srv), do: GenServer.call(srv, :go, :infinity)
  def via_map(%{srv: s}), do: {is_pid(s), s == self()}

  def maybe_stop(srv) do
    if GlaPlus.Model.choose([true, false]), do: GenServer.cast(srv, :stop)
    :ok
  end

  # looks a name up, then uses the pid: the owner may be gone by then
  def lookup_then_monitor do
    parent = self()

    b =
      spawn(fn ->
        Process.register(self(), :r11_name)
        send(parent, :ready)

        receive do
          :die -> :ok
        end
      end)

    receive do
      :ready -> :ok
    end

    send(b, :die)

    case Process.whereis(:r11_name) do
      nil ->
        :gone

      pid ->
        r = Process.monitor(pid)

        receive do
          {:DOWN, ^r, _, _, reason} -> reason
        end
    end
  end

  # signals of one process to another arrive in the order they were sent
  def kill_then_ask do
    pid =
      spawn(fn ->
        receive do
          :never -> :ok
        end
      end)

    Process.exit(pid, :kill)
    Process.alive?(pid)
  end

  def two_signals do
    Process.flag(:trap_exit, true)

    pid =
      spawn_link(fn ->
        receive do
          :never -> :ok
        end
      end)

    Process.exit(pid, :first)
    Process.exit(pid, :second)

    receive do
      {:EXIT, ^pid, r} -> r
    end
  end

  def monitor_self do
    Process.monitor(self())
    :ok
  end
end
