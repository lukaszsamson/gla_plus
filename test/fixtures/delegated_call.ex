defmodule Fix.DelegatedCall do
  use GenServer

  def never(_), do: false

  def init(x), do: {:ok, x}

  def run(a, b), do: GenServer.call(a, {:outer, b}, :infinity)

  def handle_call({:outer, b}, _from, s) do
    {:reply, GenServer.call(b, :middle, :infinity), s}
  end

  def handle_call(:middle, {pid, _} = from, mode) do
    delegate(mode, from)
    :ok = GenServer.call(pid, :callback, :infinity)
    {:noreply, mode}
  end

  def handle_call(:callback, _from, s), do: {:reply, :ok, s}

  defp delegate(:reason, from) do
    spawn(fn ->
      {_, ref} = spawn_monitor(fn -> exit({:shutdown, from}) end)

      receive do
        {:DOWN, ^ref, :process, _, {:shutdown, {pid, tag}}} -> send(pid, {tag, :done})
      end
    end)
  end

  defp delegate(:monitor, from) do
    spawn(fn ->
      child = spawn(fn -> receive do: (:go -> :ok) end)
      ref = :erlang.monitor(:process, child, tag: from)
      monitor_reply(ref, child)
    end)
  end

  defp delegate(:heir, from) do
    helper =
      spawn(fn ->
        receive do
          {:"ETS-TRANSFER", _, _, {pid, tag}} -> send(pid, {tag, :done})
        end
      end)

    spawn(fn ->
      :ets.new(:responses, [{:heir, helper, from}])
      :ok
    end)
  end

  defp delegate(:named_timer, {pid, tag}) do
    Process.send_after(:delegated_caller, {tag, :done}, 250)
    spawn(fn -> Process.register(pid, :delegated_caller) end)
  end

  defp delegate({helper, which}, from), do: send(helper, {which, from})
  defp delegate(mode, {pid, tag}), do: spawn(fn -> answer(mode, pid, tag) end)

  defp monitor_reply(ref, child) do
    send(child, :go)

    receive do
      {{pid, tag}, ^ref, :process, _, _} -> send(pid, {tag, :done})
    end
  end

  def pair do
    {pid, tag} = receive do: ({:first, from} -> from)
    {other, ref} = receive do: ({:second, from} -> from)
    # With a quiet clock both callbacks have blocked before the choice.
    Process.sleep(1)
    both = GlaPlus.Model.choose([true, false])
    send(pid, {tag, :done})
    if both, do: send(other, {ref, :done}), else: keep(other, ref)
  end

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
    if GlaPlus.Model.choose([true, false]), do: send(pid, {tag, :done}), else: keep(pid, tag)
  end

  defp answer(:wrong_tag, pid, _), do: send(pid, {:other, :done})
  defp answer(:wrong_pid, _, tag), do: send(self(), {tag, :done})

  defp answer(:blocked, pid, tag) do
    receive do
      :go -> send(pid, {tag, :done})
    end
  end

  defp keep(pid, tag) do
    Process.put(:waiting, {pid, tag})
    loop()
  end

  defp loop do
    send(self(), :next)
    receive do: (:next -> loop())
  end
end
