defmodule Fix.StageProducer do
  use GenStage

  def init(_), do: {:producer, 1}

  def handle_demand(1, next), do: {:noreply, [next], next + 1}
end

defmodule Fix.StageConsumer do
  use GenStage

  def init(owner), do: {:consumer, owner}

  def handle_subscribe(:producer, _, from, state) do
    GenStage.ask(from, 1)
    {:manual, state}
  end

  def handle_events([event], from, {owner, mode} = state) do
    send(owner, {:event, event})
    if event == 1 and mode == :ask, do: GenStage.ask(from, 1)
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

  def result(view), do: {view.result.alice, view.result.bob}
end
