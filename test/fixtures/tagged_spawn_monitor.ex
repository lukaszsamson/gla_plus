defmodule Fix.TaggedSpawnMonitor do
  @moduledoc false

  # Kernel.ParallelCompiler.load_module/3 starts its loader so.
  def loaded do
    {pid, ref} =
      :erlang.spawn_opt(fn -> :ok end, monitor: [tag: {:module_loaded, ModA}])

    receive do
      {{:module_loaded, ModA}, ^ref, :process, ^pid, :normal} -> :loaded
    end
  end

  def abnormal do
    {pid, ref} = Process.spawn(fn -> exit(:boom) end, monitor: [tag: :mine])

    receive do
      {tag, ^ref, :process, ^pid, reason} -> {tag, reason}
    end
  end

  # (the tag is a value of the run, the function is a module's)
  def mfa(n) do
    {pid, ref} =
      :erlang.spawn_opt(__MODULE__, :leave, [:done], monitor: [tag: {:job, n + 1}])

    receive do
      {tag, ^ref, :process, ^pid, reason} -> {tag, reason}
    end
  end

  def leave(reason), do: exit(reason)

  # Before the demonitor the child has ended or has not.
  def flushed do
    {_pid, ref} = :erlang.spawn_opt(fn -> :ok end, monitor: [tag: :mine])
    found = Process.demonitor(ref, [:flush, :info])

    receive do
      message -> {:left, elem(message, 0)}
    after
      0 -> {:nothing, found}
    end
  end

  # Without the flush the tagged message can be in the mailbox already.
  def not_flushed do
    {_pid, ref} = :erlang.spawn_opt(fn -> :ok end, monitor: [tag: :mine])
    Process.demonitor(ref)

    receive do
      {tag, ^ref, :process, _, reason} -> {tag, reason}
    after
      0 -> :nothing
    end
  end

  def linked do
    Process.flag(:trap_exit, true)
    {pid, ref} = :erlang.spawn_opt(fn -> exit(:boom) end, [:link, monitor: [tag: :mine]])
    down = receive(do: ({tag, ^ref, :process, ^pid, reason} -> {tag, reason}))
    exit = receive(do: ({:EXIT, ^pid, reason} -> reason))
    {down, exit}
  end

  # The child's exit ends the one that is linked to it and does not trap.
  def linked_dies do
    {_pid, _ref} = :erlang.spawn_opt(fn -> exit(:boom) end, [{:monitor, tag: :mine}, :link])
    receive(do: (:never -> :ok))
  end

  def empty do
    {pid, ref} = :erlang.spawn_opt(fn -> :ok end, monitor: [])
    receive(do: ({tag, ^ref, :process, ^pid, reason} -> {tag, reason}))
  end

  def empty_linked do
    Process.flag(:trap_exit, true)
    {pid, ref} = :erlang.spawn_opt(fn -> exit(:boom) end, [{:monitor, []}, :link])
    down = receive(do: ({tag, ^ref, :process, ^pid, reason} -> {tag, reason}))
    exit = receive(do: ({:EXIT, ^pid, reason} -> reason))
    {down, exit}
  end

  # Expects the message of a plain monitor, which does not come.
  def expects_down do
    {pid, ref} = :erlang.spawn_opt(fn -> :ok end, monitor: [tag: :mine])

    receive do
      {:DOWN, ^ref, :process, ^pid, _} -> :down
      {:mine, ^ref, :process, ^pid, _} -> :tagged
    end
  end

  def got_down(view), do: view.result.alice == {:ok, :down}

  # ---- what the model does not have

  def with_alias do
    :erlang.spawn_opt(fn -> :ok end, monitor: [tag: :mine, alias: :demonitor])
    :ok
  end

  def with_unknown do
    :erlang.spawn_opt(fn -> :ok end, monitor: [colour: :red])
    :ok
  end

  def list_is_a_value(opts) do
    :erlang.spawn_opt(fn -> :ok end, monitor: opts)
    :ok
  end

  def options_are_a_value(opts) do
    :erlang.spawn_opt(fn -> :ok end, opts)
    :ok
  end

  def two_tags do
    :erlang.spawn_opt(fn -> :ok end, monitor: [tag: :mine, tag: :other])
    :ok
  end

  def two_monitors do
    :erlang.spawn_opt(fn -> :ok end, [:monitor, monitor: [tag: :mine]])
    :ok
  end

  def with_priority do
    :erlang.spawn_opt(fn -> :ok end, priority: :high, monitor: [tag: :mine])
    :ok
  end
end
