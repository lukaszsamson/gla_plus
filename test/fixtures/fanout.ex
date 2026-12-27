# Loops whose body has an effect: each element is its own step.
defmodule Fix.Peer do
  use GenServer
  def init(_), do: {:ok, []}
  def handle_cast({:msg, m}, got), do: {:noreply, got ++ [m]}
  def handle_info({:note, m}, got), do: {:noreply, got ++ [{:note, m}]}
  def handle_call(:got, _from, got), do: {:reply, got, got}
end

defmodule Fix.Hub do
  use GenServer
  def init(_), do: {:ok, 0}

  # a broadcast: one cast per peer
  def handle_call({:publish, peers, msg}, _from, n) do
    Enum.each(peers, fn p -> GenServer.cast(p, {:msg, msg}) end)
    {:reply, :ok, n + 1}
  end

  # a broadcast in which each delivery may be lost
  def handle_call({:lossy, peers, msg}, _from, n) do
    Enum.each(peers, fn p ->
      if GlaPlus.Model.choose([true, false]), do: GenServer.cast(p, {:msg, msg})
    end)

    {:reply, :ok, n + 1}
  end
end

defmodule Fix.FanoutClient do
  def each(hub, a, b) do
    :ok = GenServer.call(hub, {:publish, [a, b], 1}, :infinity)
    :ok = GenServer.call(hub, {:publish, [b], 2}, :infinity)
    {GenServer.call(a, :got, :infinity), GenServer.call(b, :got, :infinity)}
  end

  # the accumulator survives the sends; code after the loop sees it
  def reduce(a, b) do
    n =
      Enum.reduce([a, b, a], 0, fn p, n ->
        send(p, {:note, n})
        n + 1
      end)

    {n, GenServer.call(a, :got, :infinity), GenServer.call(b, :got, :infinity)}
  end

  def captured(a, b) do
    :ok = broadcast(%{1 => {a, :first}, 2 => {a, :second}, 3 => {b, :third}})
    n = Enum.reduce([b, a], 0, &number/2)
    {n, GenServer.call(a, :got, :infinity), GenServer.call(b, :got, :infinity)}
  end

  # The recursive wrapper needs to run as process code because of
  # the sends in the local function passed to Enum.each/2.
  defp broadcast({pid, msg}), do: broadcast(%{1 => {pid, msg}})
  defp broadcast(peers), do: Enum.each(peers, &notify/1)

  defp notify({_key, {pid, value}}), do: send(pid, {:note, value})

  defp number(pid, n) do
    send(pid, {:note, n})
    n + 1
  end

  # calls inside a comprehension, results in order
  def collect(a, b) do
    GenServer.cast(a, {:msg, :x})
    GenServer.cast(b, {:msg, :y})
    answers = for p <- [a, b], do: GenServer.call(p, :got, :infinity)
    {:answers, answers, Enum.map([b, a], fn p -> length(GenServer.call(p, :got, :infinity)) end)}
  end

  # an effect reached through a function the closure calls, and a loop
  # inside a loop
  def nested(a, b) do
    Enum.each([1, 2], fn round ->
      Enum.each([a, b], fn p -> tell(p, round) end)
    end)

    {GenServer.call(a, :got, :infinity), GenServer.call(b, :got, :infinity)}
  end

  defp tell(p, m), do: GenServer.cast(p, {:msg, m})

  def lossy(hub, a, b) do
    :ok = GenServer.call(hub, {:lossy, [a, b], 1}, :infinity)
    {GenServer.call(a, :got, :infinity), GenServer.call(b, :got, :infinity)}
  end
end
