# BEAM-only control with three distinct, automatic consumers.
Code.require_file("client.ex", __DIR__)

defmodule Campaign.Recovery.Automatic do
  use GenStage

  def init(owner), do: {:consumer, owner}

  # Queue the check before GenStage sends its initial automatic ask.
  # This process handles it after that ask, before any deliveries can
  # trigger further automatic asks.
  def handle_subscribe(:producer, _, {producer, _}, owner) do
    send(self(), {:check, producer})
    {:automatic, owner}
  end

  def handle_info({:retire, from}, owner) do
    :ok = GenStage.cancel(from, :retire)
    {:noreply, [], owner}
  end

  def handle_info({:check, producer}, owner) do
    send(producer, {:report, self()})
    {:noreply, [], owner}
  end

  def handle_info({:report, owed}, owner) do
    send(owner, {:owed, owed})
    {:noreply, [], owner}
  end

  def handle_events([item], {_, ref}, owner) do
    send(owner, {:event, ref, item})
    {:noreply, [], owner}
  end

  def handle_cancel({:cancel, :retire}, {_, ref}, owner) do
    send(owner, {:retired, ref})
    {:noreply, [], owner}
  end

  def run(early) do
    {:ok, producer} = GenStage.start(Campaign.Recovery.Source, [])
    {first, 1} = subscribe(producer)
    {second, 2} = subscribe(producer)

    for {consumer, ref} <- [first, second] do
      send(consumer, {:retire, {producer, ref}})
      receive do: ({:retired, ^ref} -> :ok)
      :ok = GenStage.stop(consumer)
    end

    send(producer, {:emit, early})
    true = GenStage.estimate_buffered_count(producer) == length(early)

    {{consumer, ref}, owed} = subscribe(producer)
    if early == [1], do: send(producer, {:emit, [2]})
    items = for _ <- 1..2, do: receive(do: ({:event, ^ref, item} -> item))
    0 = GenStage.estimate_buffered_count(producer)
    :ok = GenStage.stop(consumer)
    :ok = GenStage.stop(producer)
    {owed, items}
  end

  defp subscribe(producer) do
    {:ok, consumer} = GenStage.start(__MODULE__, self())

    {:ok, ref} =
      GenStage.sync_subscribe(consumer, to: producer, cancel: :temporary, max_demand: 1)

    # Any delivery triggered by the initial ask precedes this report.
    receive do: ({:owed, n} -> {{consumer, ref}, n})
  end
end

for {early, expected} <- [{[1], {1, [2, 1]}}, {[1, 2], {0, [1, 2]}}] do
  actual = Task.await(Task.async(fn -> Campaign.Recovery.Automatic.run(early) end))
  IO.inspect(actual, label: "automatic, buffered #{inspect(early)}")
  ^expected = actual
end
