defmodule Fix.LinkSignals do
  # The connection stays up. The last message to a name must reach
  # carol before the news of bob's death reaches alice.
  def watch(bob, carol, how) do
    Process.flag(:trap_exit, true)

    case how do
      :monitor -> Process.monitor(bob)
      :link -> Process.link(bob)
    end

    send(bob, :go)

    receive do
      {:EXIT, ^bob, why} -> send(carol, {:over, why})
      {:DOWN, _, :process, ^bob, why} -> send(carol, {:over, why})
    end
  end

  def last(alice) do
    receive do: (:go -> :ok)
    send({:carol, node(alice)}, :last)
    exit(:noconnection)
  end

  def first do
    receive do
      :last -> :last
      {:over, _} -> :over
    end
  end

  def missed(view), do: view.result.carol != {:ok, :last}

  def change(bob, action) do
    Process.link(bob)
    if action != :link, do: Process.unlink(bob)
    if action == :relink, do: Process.link(bob)
    Process.register(self(), :ready)
    send(bob, :check)
  end

  def inspect_link do
    before = if Process.whereis(:ready), do: linked?(), else: :early
    receive do: (:check -> {before, linked?()})
  end

  defp linked?, do: Process.info(self(), :links) != {:links, []}

  def unlink_child do
    me = self()
    pid = spawn_link(fn -> send(me, inspect_link()) end)
    Process.unlink(pid)
    Process.register(self(), :ready)
    send(pid, :check)
    receive do: (answer -> answer)
  end

  def await_exit(bob) do
    Process.flag(:trap_exit, true)
    Process.link(bob)
    Process.register(self(), :ready)
    send(bob, :go)
    exit_of(bob)
  end

  def finish do
    unless Process.whereis(:ready) do
      receive do: (:go -> :ok)
    end

    exit(:shutdown)
  end

  def relink(pid) do
    Process.flag(:trap_exit, true)
    Process.link(pid)
    send(pid, :go)
    receive do: (:gone -> :ok)
    Process.unlink(pid)

    before =
      receive do
        {:EXIT, ^pid, why} -> why
      after
        0 -> :none
      end

    Process.link(pid)
    {before, exit_of(pid)}
  end

  defp exit_of(pid), do: receive(do: ({:EXIT, ^pid, why} -> why))

  # Tell Alice over a different connection so this can beat the EXIT.
  def notify(alice, pid) do
    ref = Process.monitor(pid)
    receive do: ({:DOWN, ^ref, _, _, _} -> send(alice, :gone))
  end

  def worker do
    receive do: (:go -> exit(:noconnection))
  end

  def repeated_links do
    Process.flag(:trap_exit, true)
    {pid, ref} = spawn_monitor(fn -> :ok end)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    try_link(pid)
    try_link(pid)
    try_link(pid)
  end

  defp try_link(pid) do
    Process.link(pid)
    Process.unlink(pid)
    false = Process.alive?(pid)

    receive do
      {:EXIT, ^pid, :noproc} -> :ok
    after
      0 -> :ok
    end
  end
end
