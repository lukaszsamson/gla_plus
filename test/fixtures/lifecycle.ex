# Links, exit signals, monitors, timers.
defmodule Fix.Worker do
  use GenServer
  def init(_), do: {:ok, 0}
  def handle_call(:ping, _from, n), do: {:reply, :pong, n}
  def handle_call(:crash, _from, _n), do: exit(:boom)
  def handle_cast(:stop, n), do: {:stop, :normal, n}
  def handle_cast(:crash, _n), do: exit(:boom)
end

# Watches a worker: by monitor, by link (trapping exits or not), by timer.
defmodule Fix.Watcher do
  use GenServer

  def init(mode) do
    if mode == :trap, do: Process.flag(:trap_exit, true)
    {:ok, %{mode: mode, seen: []}}
  end

  def handle_call({:watch, pid}, _from, s) do
    ref =
      case s.mode do
        :monitor -> Process.monitor(pid)
        _link -> Process.link(pid)
      end

    {:reply, is_reference(ref) or ref == true, s}
  end

  def handle_call({:unwatch, pid}, _from, s), do: {:reply, Process.unlink(pid), s}

  def handle_call({:remind, msg, time}, _from, s) do
    ref = Process.send_after(self(), {:reminder, msg}, time)
    {:reply, :ok, Map.put(s, :timer, ref)}
  end

  def handle_call(:forget, _from, s), do: {:reply, Process.cancel_timer(s.timer) != false, s}
  def handle_call(:seen, _from, s), do: {:reply, s.seen, s}

  def handle_info({:DOWN, _ref, :process, _pid, reason}, s),
    do: {:noreply, %{s | seen: s.seen ++ [{:down, reason}]}}

  def handle_info({:EXIT, _pid, reason}, s),
    do: {:noreply, %{s | seen: s.seen ++ [{:exit, reason}]}}

  def handle_info({:reminder, msg}, s), do: {:noreply, %{s | seen: s.seen ++ [msg]}}
end

defmodule Fix.LifecycleClient do
  # the worker dies after the watcher started watching it
  def watch_then_crash(watcher, worker) do
    true = GenServer.call(watcher, {:watch, worker}, :infinity)
    GenServer.cast(worker, :crash)
    seen(watcher)
  end

  def watch_then_stop(watcher, worker) do
    true = GenServer.call(watcher, {:watch, worker}, :infinity)
    GenServer.cast(worker, :stop)
    seen(watcher)
  end

  # the worker is dead before it is watched
  def crash_then_watch(watcher, worker) do
    GenServer.cast(worker, :crash)
    ref = Process.monitor(worker)
    # the DOWN message cannot be received in a client script; it only
    # matters here that the worker is gone before the watcher looks
    Process.demonitor(ref)
    true = GenServer.call(watcher, {:watch, worker}, :infinity)
    seen(watcher)
  end

  def unlink_then_crash(watcher, worker) do
    true = GenServer.call(watcher, {:watch, worker}, :infinity)
    true = GenServer.call(watcher, {:unwatch, worker}, :infinity)
    GenServer.cast(worker, :crash)
    seen(watcher)
  end

  # a call to a server that dies while handling it
  def call_crashing(worker), do: GenServer.call(worker, :crash, :infinity)

  def remind(watcher) do
    :ok = GenServer.call(watcher, {:remind, :tick, 100}, :infinity)
    seen(watcher)
  end

  def remind_and_forget(watcher) do
    :ok = GenServer.call(watcher, {:remind, :tick, 100}, :infinity)
    cancelled = GenServer.call(watcher, :forget, :infinity)
    {cancelled, seen(watcher)}
  end

  def kill(worker) do
    Process.exit(worker, :kill)
    Process.alive?(worker)
  end

  defp seen(watcher), do: GenServer.call(watcher, :seen, :infinity)
end
