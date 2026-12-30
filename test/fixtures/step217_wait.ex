# Programs for test/step217_wait_cycle_test.exs.
defmodule Fix.Step217.Wait do
  @moduledoc """
  A calls B, and B calls A back while it has A's request. Before that B gives
  the tag of the request to somebody else, or to nobody (`how`).
  """
  use GenServer

  def init(arg), do: {:ok, arg}

  def run(how, helper \\ nil) do
    {:ok, a} = GenServer.start(__MODULE__, nil)
    {:ok, b} = GenServer.start(__MODULE__, nil)
    GenServer.call(a, {:outer, b, how, helper}, :infinity)
  end

  # Three servers in a circle: the third one has the tag of the first call.
  def circle do
    {:ok, a} = GenServer.start(__MODULE__, nil)
    {:ok, b} = GenServer.start(__MODULE__, nil)
    {:ok, c} = GenServer.start(__MODULE__, nil)
    GenServer.call(a, {:outer, b, {:third, c}, nil}, :infinity)
  end

  # Two calls that wait for their answers, each in a cycle of two. The second
  # is answered by a process that waits until the first one is over.
  def first(second_helper) do
    result = run(:state)
    send(second_helper, :over)
    result
  end

  def helps_after do
    receive do: ({:answer, {pid, tag}} -> receive(do: (:over -> send(pid, {tag, :done}))))
    :helped
  end

  # A client that has nothing to do with them.
  def counts(0), do: :counted

  def counts(n) do
    send(self(), n)
    receive do: (^n -> counts(n - 1))
  end

  # ... and two that never stop.
  def ping(other) do
    send(other, :ping)
    receive do: (:ping -> ping(other))
  end

  # A client that answers for B.
  def helps do
    receive do: ({:answer, {pid, tag}} -> send(pid, {tag, :done}))
    :helped
  end

  def helps_from_table do
    receive do
      :look ->
        [{_, {pid, tag}}] = :ets.lookup(:step217, :from)
        send(pid, {tag, :done})
    end

    :helped
  end

  def helps_from_term do
    receive do
      :look ->
        {pid, tag} = :persistent_term.get(:step217)
        send(pid, {tag, :done})
    end

    :helped
  end

  # For real nodes: the caller and the servers on one, the helper on the other.
  def left(right), do: run(:sent, right)
  def right(_left), do: helps()

  def handle_call({:outer, b, how, helper}, _, s),
    do: {:reply, GenServer.call(b, {:middle, how, helper}, :infinity), s}

  def handle_call({:middle, how, helper}, from, s) do
    gives(how, from, helper)
    {a, _} = from
    calls = if match?({:third, _}, how), do: {elem(how, 1), {:pass_on, a}}, else: {a, :callback}
    :ok = GenServer.call(elem(calls, 0), elem(calls, 1), :infinity)
    {:noreply, s}
  end

  def handle_call({:pass_on, a}, _, s), do: {:reply, GenServer.call(a, :callback, :infinity), s}
  def handle_call(:callback, _, s), do: {:reply, :ok, s}

  def handle_cast({:keep, from}, _), do: {:noreply, from, {:continue, :later}}

  def handle_continue(:later, from) do
    send(self(), :answer)
    {:noreply, from}
  end

  def handle_info(:answer, {pid, tag}) do
    send(pid, {tag, :done})
    {:noreply, nil}
  end

  def handle_info(_, s), do: {:noreply, s}

  # ---- somebody answers
  defp gives(:spawned, {pid, tag}, _), do: spawn(fn -> send(pid, {tag, :done}) end)
  defp gives(:sent, from, helper), do: send(helper, {:answer, from})
  defp gives(:timer, {pid, tag}, _), do: Process.send_after(pid, {tag, :done}, 1)

  defp gives(:slow_timer, {pid, tag}, _) do
    spawn(fn ->
      Process.send_after(self(), :now, 1)
      receive do: (:now -> send(pid, {tag, :done}))
    end)
  end

  defp gives(:state, from, _) do
    {:ok, c} = GenServer.start(__MODULE__, nil)
    GenServer.cast(c, {:keep, from})
  end

  defp gives(:dictionary, from, _) do
    spawn(fn ->
      Process.put(:from, from)
      send(self(), :go)
      receive do: (:go -> :ok)
      {pid, tag} = Process.get(:from)
      send(pid, {tag, :done})
    end)
  end

  defp gives(:table, from, helper) do
    :step217 = :ets.new(:step217, [:named_table, :public])
    true = :ets.insert(:step217, {:from, from})
    send(helper, :look)
  end

  defp gives(:term, from, helper) do
    :ok = :persistent_term.put(:step217, from)
    send(helper, :look)
  end

  # ---- nobody does
  defp gives(:nobody, _, _), do: :ok

  defp gives(:dead, from, _) do
    {pid, ref} =
      spawn_monitor(fn ->
        send(self(), from)
        receive do: ({_, _} -> :ok)
      end)

    receive do: ({:DOWN, ^ref, _, ^pid, _} -> :ok)
  end

  # (it asks A before it answers, and A waits)
  defp gives(:blocked, {pid, tag}, _) do
    spawn(fn ->
      :ok = GenServer.call(pid, :callback, :infinity)
      send(pid, {tag, :done})
    end)
  end

  # (it waits for what nobody sends)
  defp gives(:idle, {pid, tag}, _),
    do: spawn(fn -> receive do: (:go -> send(pid, {tag, :done})) end)

  defp gives(:itself, {pid, _} = from, _), do: send(pid, {:answer, from})
  defp gives({:third, c}, from, _), do: send(c, {:answer, from})
end
