defmodule Campaign.Recovery.Source do
  use GenStage

  def init(_), do: {:producer, 0, buffer_size: 2}

  # Keep all demand until the corresponding events become available.
  def handle_demand(count, owed), do: {:noreply, [], owed + count}

  def handle_info({:emit, items}, owed) when length(items) <= owed do
    {:noreply, items, owed - length(items)}
  end

  def handle_info({:report, consumer}, owed) do
    send(consumer, {:report, owed})
    {:noreply, [], owed}
  end
end

defmodule Campaign.Recovery.Sink do
  use GenStage

  def init(owner), do: {:consumer, {owner, nil, []}}

  def handle_subscribe(:producer, _, from, {owner, _, seen}) do
    {:manual, {owner, from, seen}}
  end

  def handle_info({:step, demand, items}, {_, {producer, _} = from, _} = state) do
    if demand > 0, do: :ok = GenStage.ask(from, demand)
    if items != [], do: send(producer, {:emit, items})
    send(producer, {:report, self()})
    {:noreply, [], state}
  end

  def handle_info({:report, owed}, {owner, _, seen} = state) do
    send(owner, {:snapshot, seen, owed})
    {:noreply, [], state}
  end

  def handle_events(items, from, {owner, from, seen}) do
    {:noreply, [], {owner, from, seen ++ items}}
  end

  def handle_cancel({:cancel, :replace}, {_, ref}, {owner, _, _} = state) do
    send(owner, {:cancelled, ref})
    {:noreply, [], state}
  end
end

defmodule Campaign.Recovery do
  alias Campaign.Recovery.{Source, Sink}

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
    {:ok, producer} = GenStage.start(Source, [])
    {:ok, consumer} = GenStage.start(Sink, self())
    opts = [to: producer, cancel: :temporary, max_demand: 2]
    {:ok, first} = GenStage.sync_subscribe(consumer, opts)
    stages = {consumer, producer}

    {[], 0, 2} = step(stages, 2, [])
    middle = replace(consumer, first, opts)
    early = if mode == :full, do: [1, 2], else: [1]
    {[], count, owed} = step(stages, 0, early)
    true = count == length(early) and count + owed == 2

    last = replace(consumer, middle, opts)
    true = last != first and last != middle and first != middle
    result = recover(stages, mode)
    :ok = GenServer.stop(consumer)
    :ok = GenServer.stop(producer)
    result
  end

  defp replace(consumer, ref, opts) do
    {:ok, next} = GenStage.sync_resubscribe(consumer, ref, :replace, opts)
    receive do: ({:cancelled, ^ref} -> next)
  end

  defp recover(stages, :full) do
    {step(stages, 1, []), step(stages, 1, [])}
  end

  defp recover(stages, :partial) do
    {step(stages, 1, []), step(stages, 0, [2]), step(stages, 1, [])}
  end

  defp recover(stages, :both) do
    {step(stages, 2, []), step(stages, 0, [2])}
  end

  # A marker follows every ask and emission from the consumer to the
  # producer. Its reply follows any deliveries in the opposite direction.
  defp step({consumer, producer}, demand, items) do
    send(consumer, {:step, demand, items})

    receive do
      {:snapshot, seen, owed} -> {seen, GenStage.estimate_buffered_count(producer), owed}
    end
  end

  def observed(view), do: elem(view.result.c1, 1)

  def drained(view) do
    {:ok, {first, _, _}} = view.result.c1
    first == {[1], 0, 1}
  end
end
