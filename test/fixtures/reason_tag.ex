defmodule Fix.ReasonTag do
  # The helper of Fix.ExplicitReply's cycle gives the tag away and has it
  # back only in the exit reason of a process that has ended.
  def help(how, answer) do
    from = receive do: (from -> back(how, from))

    if answer do
      GenServer.reply(from, :done)
    else
      Process.put(:held, from)
      loop()
    end
  end

  # No global deadlock: the helper can always go on.
  defp loop do
    send(self(), :next)
    receive do: (:next -> loop())
  end

  defp back(:start_link, from) do
    Process.flag(:trap_exit, true)
    {:error, {:shutdown, back}} = GenServer.start_link(Fix.ReasonTag.Server, {:stop, from})
    back
  end

  defp back(:call, from) do
    {:ok, pid} = GenServer.start(Fix.ReasonTag.Server, nil)
    send(pid, {:keep, from})

    try do
      GenServer.call(pid, :end, :infinity)
    catch
      :exit, {{:shutdown, back}, _} -> back
    end
  end

  defp back(:link, from) do
    Process.flag(:trap_exit, true)
    pid = spawn_link(fn -> exit({:shutdown, from}) end)
    receive do: ({:EXIT, ^pid, {:shutdown, back}} -> back)
  end

  # The reason goes over a link first: the monitored process ends of it.
  defp back(:chain, from) do
    {pid, ref} = spawn_monitor(fn -> between() end)
    send(pid, {:keep, from})
    receive do: ({:DOWN, ^ref, _, _, {:shutdown, back}} -> back)
  end

  # (:exit or :stop, in init/1)
  defp back(how, from) do
    {:error, {:shutdown, back}} = GenServer.start(Fix.ReasonTag.Server, {how, from})
    back
  end

  defp between do
    receive do: ({:keep, from} -> spawn_link(fn -> exit({:shutdown, from}) end))
    receive do: (:never -> :ok)
  end
end

defmodule Fix.ReasonTag.Server do
  use GenServer

  def init({:exit, from}), do: exit({:shutdown, from})
  def init({:stop, from}), do: {:stop, {:shutdown, from}}
  def init(nil), do: {:ok, nil}

  def handle_info({:keep, from}, nil), do: {:noreply, from}
  def handle_call(:end, _from, from), do: exit({:shutdown, from})
end
