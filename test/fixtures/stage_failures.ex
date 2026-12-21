defmodule Fix.StageFailureProducer do
  use GenStage

  def init({owner, keep}), do: {:producer, owner, buffer_size: 2, buffer_keep: keep}

  def handle_demand(count, owner) do
    send(owner, {:demand, count})
    {:noreply, [], owner}
  end

  def handle_call({:emit, items}, _from, owner), do: {:reply, :ok, items, owner}

  def handle_info(:emit_replacement, owner) do
    send(owner, :replacement_requested)
    {:noreply, [2], owner}
  end

  def handle_cancel(reason, _, owner) do
    send(owner, {:producer_cancel, reason})
    {:noreply, [], owner}
  end

  def format_discarded(count, owner) do
    send(owner, {:discarded, count})
    false
  end
end

defmodule Fix.StageFailureConsumer do
  use GenStage

  def init(owner), do: {:consumer, owner}

  def handle_subscribe(:producer, opts, {producer, _} = from, owner) do
    :ok = GenStage.ask(from, Keyword.get(opts, :max_demand), [:noconnect])
    if Keyword.get(opts, :emit), do: send(producer, :emit_replacement)
    {:manual, owner}
  end

  def handle_events(items, {_, ref}, owner) do
    send(owner, {:events, ref, items})
    {:noreply, [], owner}
  end

  def handle_cancel(reason, {_, ref}, owner) do
    send(owner, {:consumer_cancel, ref, reason})
    {:noreply, [], owner}
  end
end

defmodule Fix.StageFailures do
  def callbacks do
    [
      {Fix.StageFailureProducer, :handle_call},
      {Fix.StageFailureProducer, :handle_demand},
      {Fix.StageFailureProducer, :handle_info},
      {Fix.StageFailureProducer, :handle_cancel},
      {Fix.StageFailureProducer, :format_discarded},
      {Fix.StageFailureConsumer, :handle_events},
      {Fix.StageFailureConsumer, :handle_cancel},
      {GenStage.DemandDispatcher, :ask},
      {GenStage.DemandDispatcher, :cancel}
    ]
  end

  def result(view), do: {view.result.alice, view.result.bob}

  defp producer(keep) do
    {:ok, producer} = GenStage.start(Fix.StageFailureProducer, {self(), keep})
    producer
  end

  defp consumer do
    {:ok, consumer} = GenStage.start(Fix.StageFailureConsumer, self())
    consumer
  end

  defp subscribe(consumer, producer, demand, emit \\ false) do
    {:ok, ref} =
      GenStage.sync_subscribe(consumer,
        to: producer,
        cancel: :temporary,
        max_demand: demand,
        emit: emit
      )

    ref
  end

  defp take(ref), do: receive(do: ({:events, ^ref, items} -> items))
  defp cancel(ref), do: receive(do: ({:consumer_cancel, ^ref, reason} -> reason))
  defp ready, do: receive(do: ({:ready, producer} -> producer))

  defp first_demand(bob) do
    producer = producer(:last)
    send(bob, {:ready, producer})
    receive do: ({:demand, 1} -> producer)
  end

  def producer_dies(bob) do
    producer = first_demand(bob)
    true = Process.exit(producer, :kill)
    :ok
  end

  def watch_producer(_alice) do
    producer = ready()
    ref = subscribe(consumer(), producer, 1)
    cancel(ref)
  end

  def watch_consumer(bob) do
    _producer = first_demand(bob)
    send(bob, :demand_issued)
    reason = receive do: ({:producer_cancel, reason} -> reason)
    send(bob, :cancelled)
    {reason, replacement_demand()}
  end

  def restart_consumer(_alice) do
    producer = ready()
    old_consumer = consumer()
    old_ref = subscribe(old_consumer, producer, 1)
    receive do: (:demand_issued -> :ok)
    true = Process.exit(old_consumer, :kill)
    receive do: (:cancelled -> :ok)

    new_consumer = consumer()
    ref = subscribe(new_consumer, producer, 1, true)
    {old_consumer != new_consumer, old_ref != ref, take(ref)}
  end

  def cut(bob) do
    producer = first_demand(bob)
    # The producer dispatched event 1 before answering the local call.
    # It may still be on the wire when the link is cut.
    :ok = GenStage.call(producer, {:emit, [1]})
    true = Node.disconnect(node(bob))
    reason = receive do: ({:producer_cancel, reason} -> reason)
    receive do: (:reconnected -> send(bob, :ready_again))
    {reason, replacement_demand()}
  end

  defp replacement_demand do
    # Both messages come from the producer. If it had to ask the callback
    # for more events, that notice precedes the replacement marker.
    receive do
      {:demand, 1} -> receive do: (:replacement_requested -> :new_demand)
      :replacement_requested -> :outstanding_demand
    end
  end

  def reconnect(alice) do
    producer = ready()
    consumer = consumer()
    old = subscribe(consumer, producer, 1)
    {before_cut, reason} = until_cancel(old)
    true = Node.connect(node(alice))
    send(alice, :reconnected)
    receive do: (:ready_again -> :ok)
    new = subscribe(consumer, producer, 1, true)
    {before_cut, reason, old != new, take(new)}
  end

  defp until_cancel(ref) do
    receive do
      {:events, ^ref, items} -> {items, cancel(ref)}
      {:consumer_cancel, ^ref, reason} -> {[], reason}
    end
  end

  def keep_first(bob), do: overflow(bob, :first)
  def keep_last(bob), do: overflow(bob, :last)

  defp overflow(bob, keep) do
    producer = producer(keep)
    :ok = GenStage.call(producer, {:emit, [1, 2, 3, 4]})
    buffered = GenStage.estimate_buffered_count(producer)
    send(bob, {:ready, producer})
    receive do: ({:discarded, dropped} -> {buffered, dropped})
  end

  def drain(_alice) do
    producer = ready()
    take(subscribe(consumer(), producer, 2))
  end
end
