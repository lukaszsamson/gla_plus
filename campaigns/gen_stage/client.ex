defmodule Campaign.Source do
  use GenStage

  def init(owner), do: {:producer, owner, buffer_size: 1}

  def handle_demand(1, owner) do
    send(owner, :demand)
    {:noreply, [], owner}
  end

  def handle_info(:emit, owner), do: {:noreply, [:job], owner}
end

defmodule Campaign.Sink do
  use GenStage

  def init(owner), do: {:consumer, owner}

  def handle_subscribe(:producer, _, from, owner) do
    :ok = GenStage.ask(from, 1)
    {:manual, {owner, from}}
  end

  def handle_info(:cancel, {owner, from} = state) do
    :ok = GenStage.cancel(from, :retire)
    send(owner, :requested)
    {:noreply, [], state}
  end

  def handle_events([:job], from, {owner, from} = state) do
    send(owner, :job)
    {:noreply, [], state}
  end

  def handle_cancel({:cancel, :retire}, from, {owner, from} = state) do
    send(owner, :confirmed)
    {:noreply, [], state}
  end
end

defmodule Campaign.Demand do
  alias Campaign.{Source, Sink}

  # Include callbacks reached through dynamic apply in GenStage.
  def callbacks do
    [
      {Source, :handle_demand},
      {Source, :handle_info},
      {Sink, :handle_info},
      {Sink, :handle_cancel},
      {Sink, :handle_events},
      {GenStage.DemandDispatcher, :ask},
      {GenStage.DemandDispatcher, :cancel}
    ]
  end

  def run(mode) do
    {:ok, producer} = GenStage.start(Source, self())
    {:ok, consumer} = GenStage.start(Sink, self())
    {:ok, _} = GenStage.sync_subscribe(consumer, to: producer, cancel: :temporary, max_demand: 1)
    receive do: (:demand -> :ok)
    result = exercise(mode, producer, consumer)
    :ok = GenServer.stop(consumer)
    :ok = GenServer.stop(producer)
    result
  end

  defp exercise(:emit_first, producer, consumer) do
    buffered = emit(producer)
    cancel(consumer)
    {confirmed(0), buffered}
  end

  defp exercise(:confirmed, producer, consumer) do
    cancel(consumer)
    delivered = confirmed(0)
    {delivered, emit(producer)}
  end

  defp exercise(:race, producer, consumer) do
    cancel(consumer)
    buffered = emit(producer)
    {confirmed(0), buffered}
  end

  defp cancel(consumer) do
    send(consumer, :cancel)
    receive do: (:requested -> :ok)
  end

  # Both signals are sent by the driver to the same producer.
  defp emit(producer) do
    send(producer, :emit)
    GenStage.estimate_buffered_count(producer)
  end

  # The consumer reports deliveries and its cancellation in callback order.
  defp confirmed(count) do
    receive do
      :job -> confirmed(count + 1)
      :confirmed -> count
    end
  end

  def observed(view), do: elem(view.result.c1, 1)
  def buffered(view), do: view.result.c1 == {:ok, {0, 1}}
end
