defmodule Fix.DelegatedCall do
  use GenServer

  def never(_), do: false

  def init(x), do: {:ok, x}

  def run(a, b), do: GenServer.call(a, {:outer, b}, :infinity)

  def handle_call({:outer, b}, _from, s) do
    {:reply, GenServer.call(b, :middle, :infinity), s}
  end

  def handle_call(:middle, {pid, tag}, mode) do
    spawn(fn -> answer(mode, pid, tag) end)
    :ok = GenServer.call(pid, :callback, :infinity)
    {:noreply, mode}
  end

  def handle_call(:callback, _from, s), do: {:reply, :ok, s}

  defp answer(:plain, pid, tag), do: send(pid, {tag, :done})

  defp answer(:later, pid, tag) do
    send(self(), :before)

    receive do
      :before -> send(pid, {tag, :done})
    end
  end

  defp answer(:race, pid, tag) do
    if GlaPlus.Model.choose([true, false]), do: send(pid, {tag, :done})
  end

  defp answer(:strand, pid, tag) do
    if GlaPlus.Model.choose([true, false]) do
      send(pid, {tag, :done})
    else
      Process.put(:waiting, {pid, tag})
      loop()
    end
  end

  defp answer(:wrong_tag, pid, _), do: send(pid, {:other, :done})
  defp answer(:wrong_pid, _, tag), do: send(self(), {tag, :done})

  defp answer(:blocked, pid, tag) do
    receive do
      :go -> send(pid, {tag, :done})
    end
  end

  defp loop do
    send(self(), :next)
    receive do: (:next -> loop())
  end
end
