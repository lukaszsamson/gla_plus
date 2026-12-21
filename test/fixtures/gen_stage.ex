defmodule Fix.StageProducer do
  use GenStage

  def init(:burst), do: {:producer, :burst, buffer_size: 2}
  def init(_), do: {:producer, 1}

  def handle_demand(1, :burst), do: {:noreply, [1, 2, 3], 4}
  def handle_demand(1, next), do: {:noreply, [next], next + 1}
end

defmodule Fix.StageConsumer do
  use GenStage

  def init(owner), do: {:consumer, owner}

  def handle_subscribe(:producer, _, from, state) do
    GenStage.ask(from, 1)
    {:manual, state}
  end

  def handle_events([event], {_, ref}, {owner, :buffer} = state) do
    send(owner, {:event, ref, event})
    {:noreply, [], state}
  end

  def handle_events([event], from, {owner, mode} = state) do
    send(owner, {:event, event})
    if event == 1 and mode == :ask, do: GenStage.ask(from, 1)
    {:noreply, [], state}
  end

  def handle_info({:ask, from}, state) do
    GenStage.ask(from, 1)
    {:noreply, [], state}
  end

  def handle_cancel(reason, {_, ref}, {owner, :buffer} = state) do
    send(owner, {:cancelled, ref, reason})
    {:noreply, [], state}
  end

  def handle_cancel(reason, _, {owner, _} = state) do
    send(owner, {:cancelled, reason})
    {:noreply, [], state}
  end
end

defmodule Fix.Stage do
  # The dispatcher calls are apply/3 with both module and name in variables.
  def callbacks,
    do: [
      {Fix.StageProducer, :handle_demand},
      {GenStage.DemandDispatcher, :ask},
      {GenStage.DemandDispatcher, :cancel}
    ]

  def produce(bob) do
    {:ok, producer} = GenStage.start(Fix.StageProducer, [])
    send(bob, {:ready, producer})
    :ok
  end

  def consume(alice), do: consume(alice, :ask)
  def stall(alice), do: consume(alice, :stall)

  defp consume(alice, mode) do
    producer = receive do: ({:ready, pid} -> pid)
    {:ok, consumer} = GenStage.start(Fix.StageConsumer, {self(), mode})
    {:ok, _} = GenStage.sync_subscribe(consumer, to: producer, cancel: :temporary, max_demand: 1)
    a = receive do: ({:event, item} -> item)
    b = receive do: ({:event, item} -> item)
    true = Node.disconnect(node(alice))
    receive do: ({:cancelled, reason} -> {a, b, reason})
  end

  # Read the buffer locally. A remote call would force node_steps back to :apart.
  def burst(bob) do
    {:ok, producer} = GenStage.start(Fix.StageProducer, :burst)
    send(bob, {:ready, producer})
    counts(producer, bob, 3)
  end

  defp counts(_, _, 0), do: :ok

  defp counts(producer, bob, left) do
    receive do
      :count ->
        send(bob, {:buffered, GenStage.estimate_buffered_count(producer)})
        counts(producer, bob, left - 1)
    end
  end

  def replace(alice), do: resubscribe(alice, :new)
  def stale(alice), do: resubscribe(alice, :old)

  defp resubscribe(alice, tag) do
    producer = receive do: ({:ready, pid} -> pid)
    {:ok, consumer} = GenStage.start(Fix.StageConsumer, {self(), :buffer})
    opts = [to: producer, cancel: :temporary, max_demand: 1]
    {:ok, old} = GenStage.sync_subscribe(consumer, opts)
    first = event(alice, old)
    {:ok, new} = GenStage.sync_resubscribe(consumer, old, :replace, opts)
    reason = receive do: ({:cancelled, ^old, why} -> why)
    second = event(alice, new)
    ref = if tag == :new, do: new, else: old
    send(consumer, {:ask, {producer, ref}})
    {old != new, reason, first, second, event(alice, new)}
  end

  defp event(alice, ref) do
    item = receive do: ({:event, ^ref, value} -> value)
    send(alice, :count)
    receive do: ({:buffered, count} -> {item, count})
  end

  def result(view), do: {view.result.alice, view.result.bob}
end
