# The runtime's primitives, one small program each. The result on the
# BEAM is the expected one. Results hold no pids or references.
defmodule Fix.Prim do
  defp gone do
    {pid, ref} = spawn_monitor(fn -> :ok end)
    receive(do: ({:DOWN, ^ref, _, _, _} -> pid))
  end

  defp flush(acc \\ []) do
    receive do
      m -> flush([m | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp waiter, do: spawn(fn -> receive(do: (:stop -> :ok)) end)

  # ---- links and exit signals ------------------------------------------
  def link_dead do
    dead = gone()

    try do
      Process.link(dead)
    rescue
      e in ErlangError -> {:error, e.original}
    end
  end

  def link_dead_trapping do
    Process.flag(:trap_exit, true)
    dead = gone()
    true = Process.link(dead)
    receive(do: ({:EXIT, ^dead, reason} -> reason))
  end

  def linked_normal_exit do
    pid = spawn_link(fn -> receive(do: (:go -> :ok)) end)
    ref = Process.monitor(pid)
    send(pid, :go)
    receive(do: ({:DOWN, ^ref, _, _, reason} -> {reason, flush()}))
  end

  def kill_trapping do
    Process.flag(:trap_exit, true)
    pid = spawn_link(fn -> receive(do: (:never -> :ok)) end)
    Process.exit(pid, :kill)
    receive(do: ({:EXIT, ^pid, reason} -> reason))
  end

  def unlink_then_crash do
    Process.flag(:trap_exit, true)
    pid = spawn_link(fn -> receive(do: (:go -> exit(:boom))) end)
    Process.unlink(pid)
    ref = Process.monitor(pid)
    send(pid, :go)
    receive(do: ({:DOWN, ^ref, _, _, reason} -> {reason, flush()}))
  end

  def exit_self_trapping do
    Process.flag(:trap_exit, true)
    Process.exit(self(), :poke)
    me = self()
    receive(do: ({:EXIT, ^me, reason} -> reason))
  end

  def exit_normal_to_other do
    pid = waiter()
    Process.exit(pid, :normal)
    alive = Process.alive?(pid)
    send(pid, :stop)
    alive
  end

  def crash_takes_linked do
    Process.flag(:trap_exit, true)

    a =
      spawn_link(fn ->
        spawn_link(fn -> exit(:inner) end)
        receive(do: (:never -> :ok))
      end)

    receive(do: ({:EXIT, ^a, reason} -> reason))
  end

  # ---- monitors -----------------------------------------------------------
  def monitor_dead do
    dead = gone()
    ref = Process.monitor(dead)
    receive(do: ({:DOWN, ^ref, :process, ^dead, reason} -> reason))
  end

  def demonitor_flush do
    pid = spawn(fn -> :ok end)
    ref = Process.monitor(pid)
    other = Process.monitor(pid)
    receive(do: ({:DOWN, ^other, _, _, _} -> :ok))
    Process.demonitor(ref, [:flush])
    flush()
  end

  def demonitor_info do
    pid = waiter()
    ref = Process.monitor(pid)
    a = Process.demonitor(ref, [:info])
    b = Process.demonitor(ref, [:info])
    send(pid, :stop)
    {a, b}
  end

  def monitor_twice do
    pid = spawn(fn -> receive(do: (:go -> exit(:x))) end)
    r1 = Process.monitor(pid)
    r2 = Process.monitor(pid)
    send(pid, :go)
    a = receive(do: ({:DOWN, ^r1, _, _, reason} -> reason))
    b = receive(do: ({:DOWN, ^r2, _, _, reason} -> reason))
    {a, b, r1 != r2}
  end

  def monitor_name do
    pid = spawn(fn -> receive(do: (:go -> exit(:named))) end)
    Process.register(pid, :prim_named)
    ref = Process.monitor(:prim_named)
    send(pid, :go)

    receive(
      do: ({:DOWN, ^ref, :process, who, reason} -> {who, reason, Process.whereis(:prim_named)})
    )
  end

  def monitor_no_name do
    ref = Process.monitor(:prim_nobody)
    receive(do: ({:DOWN, ^ref, :process, who, reason} -> {who, reason}))
  end

  # ---- aliases --------------------------------------------------------------
  def alias_unalias do
    a = Process.alias()
    send(a, :one)
    r1 = Process.unalias(a)
    send(a, :two)
    r2 = Process.unalias(a)
    {r1, r2, flush()}
  end

  def alias_demonitor do
    pid = waiter()
    a = Process.monitor(pid, alias: :demonitor)
    send(a, :before)
    Process.demonitor(a)
    send(a, :after)
    send(pid, :stop)
    flush()
  end

  def alias_ends_with_down do
    pid = spawn(fn -> receive(do: ({:reply_to, a} -> send(a, :from_child))) end)
    a = Process.monitor(pid, alias: :demonitor)
    send(pid, {:reply_to, a})
    receive(do: ({:DOWN, ^a, _, _, _} -> :ok))
    send(a, :late)
    flush()
  end

  def alias_explicit_survives do
    pid = spawn(fn -> :ok end)
    a = Process.monitor(pid, alias: :explicit_unalias)
    receive(do: ({:DOWN, ^a, _, _, _} -> :ok))
    send(a, :still)
    r = flush()
    {r, Process.unalias(a)}
  end

  def alias_of_other do
    me = self()
    spawn(fn -> send(me, {:alias, Process.alias()}) end)
    a = receive(do: ({:alias, a} -> a))
    # not mine to take away
    Process.unalias(a)
  end

  # ---- timers ----------------------------------------------------------------
  def cancel_before do
    ref = Process.send_after(self(), :tick, 1000)
    a = Process.cancel_timer(ref)
    b = Process.cancel_timer(ref)
    {is_integer(a), b, flush()}
  end

  def cancel_after do
    ref = Process.send_after(self(), :tick, 0)
    receive(do: (:tick -> :ok))
    Process.cancel_timer(ref)
  end

  def timer_order do
    Process.send_after(self(), :second, 500)
    Process.send_after(self(), :first, 10)
    a = receive(do: (m -> m))
    b = receive(do: (m -> m))
    {a, b}
  end

  def start_timer_shape do
    ref = :erlang.start_timer(0, self(), :payload)
    receive(do: ({:timeout, ^ref, msg} -> msg))
  end

  def timer_to_dead do
    dead = gone()
    ref = Process.send_after(dead, :tick, 0)
    is_reference(ref)
  end

  def read_timer do
    ref = Process.send_after(self(), :tick, 1000)
    a = Process.read_timer(ref)
    Process.cancel_timer(ref)
    {is_integer(a), Process.read_timer(ref)}
  end

  # ---- names -------------------------------------------------------------------
  def name_free_after_death do
    pid = spawn(fn -> receive(do: (:go -> :ok)) end)
    Process.register(pid, :prim_once)
    ref = Process.monitor(pid)
    send(pid, :go)
    receive(do: ({:DOWN, ^ref, _, _, _} -> :ok))
    again = Process.register(self(), :prim_once)
    {again, Process.whereis(:prim_once) == self(), Process.unregister(:prim_once)}
  end

  def send_to_no_name do
    try do
      send(:prim_nobody, :hi)
    rescue
      ArgumentError -> :badarg
    end
  end

  def unregister_unknown do
    try do
      Process.unregister(:prim_nobody)
    rescue
      ArgumentError -> :badarg
    end
  end

  # ---- exceptions ----------------------------------------------------------------
  def raise_in_spawned do
    {pid, ref} = spawn_monitor(fn -> raise "boom" end)

    receive(
      do: ({:DOWN, ^ref, _, ^pid, {%RuntimeError{message: m}, stack}} -> {m, is_list(stack)})
    )
  end

  def throw_in_spawned do
    {pid, ref} = spawn_monitor(fn -> throw(:ball) end)
    receive(do: ({:DOWN, ^ref, _, ^pid, {{:nocatch, what}, stack}} -> {what, is_list(stack)}))
  end

  def after_runs do
    me = self()

    {pid, ref} =
      spawn_monitor(fn ->
        try do
          exit(:leaving)
        after
          send(me, :cleaned)
        end
      end)

    receive(do: ({:DOWN, ^ref, _, ^pid, reason} -> {reason, flush()}))
  end

  def catch_kinds do
    for f <- [
          fn -> throw(:t) end,
          fn -> exit(:e) end,
          fn -> :erlang.error(:r) end,
          fn -> :fine end
        ] do
      try do
        f.()
      catch
        kind, value -> {kind, value}
      end
    end
  end

  def reraise_keeps do
    try do
      try do
        raise ArgumentError, "inner"
      rescue
        e -> reraise e, __STACKTRACE__
      end
    rescue
      e in ArgumentError -> e.message
    end
  end

  def call_dead do
    dead = gone()

    try do
      GenServer.call(dead, :hi)
    catch
      :exit, {reason, {GenServer, :call, [_, :hi, 5000]}} -> reason
    end
  end
end
