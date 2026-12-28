defmodule Campaign.Batches do
  alias Broadway.{Acknowledger, CallerAcknowledger, Message}
  alias Broadway.Topology.BatcherStage

  defp message(i) do
    %Message{data: i, acknowledger: CallerAcknowledger.init({self(), :group}, nil)}
  end

  @behaviour Broadway.Acknowledger
  @impl true
  def ack(:group, [%{data: 1}, %{data: 3}], [%{data: 2}]) do
    Process.put(:count, Process.get(:count, 0) + 1)
    :ok
  end

  def run(mode) when mode in [:once, :twice, :caller] do
    messages = [message(1), Message.failed(message(2), :failed), message(3)]

    messages =
      if mode == :caller,
        do: messages,
        else: Enum.map(messages, &%{&1 | acknowledger: {__MODULE__, :group, nil}})

    acked = Message.ack_immediately(messages)
    final = if mode == :twice, do: messages, else: acked
    [a, b, c] = final
    Acknowledger.ack_messages([a, c], [b])

    if mode == :caller do
      receive do
        {:ack, :group, [%{data: 1}, %{data: 3}], [%{data: 2}]} ->
          receive do
            {:ack, :group, _, _} -> :duplicate
          after
            0 -> :once
          end
      end
    else
      case Process.get(:count) do
        1 -> :once
        2 -> :duplicate
      end
    end
  end

  # Same key, two partitions. Filling the odd partition must leave the
  # even message and its own timer in place.
  def run(:partitions) do
    {:producer_consumer, s, dispatcher: {GenStage.PartitionDispatcher, opts}} =
      BatcherStage.init(
        batch_size: 2,
        batch_timeout: 100,
        batcher: :demo,
        partition_by: fn msg -> msg.data end,
        concurrency: 2
      )

    {:noreply, [odd], s} =
      BatcherStage.handle_events([message(1), message(2), message(3)], nil, s)

    {:noreply, [even], s} = BatcherStage.handle_info(:cancel_consumers, s)
    hash = opts[:hash]
    {^odd, 1} = hash.(odd)
    {^even, 0} = hash.(even)
    finish(s, [odd, even])
  end

  # Each key has its own budget. A flush flag survives the next message
  # of the same key in the same delivery, even below the size threshold.
  def run(:splitter) do
    splitter = fn msg, left ->
      if msg.data >= left, do: {:emit, 10}, else: {:cont, left - msg.data}
    end

    {:producer_consumer, s, _} =
      BatcherStage.init(batch_size: {10, splitter}, batch_timeout: 100, batcher: :demo)

    events = [
      Message.put_batch_key(message(4), :a),
      Message.put_batch_key(message(1), :b),
      Message.put_batch_key(message(6), :a),
      message(2) |> Message.put_batch_key(:b) |> Message.put_batch_mode(:flush),
      Message.put_batch_key(message(3), :b)
    ]

    {:noreply, batches, s} = BatcherStage.handle_events(events, nil, s)
    finish(s, batches)
  end

  # Hold a real timeout across delivery by size. The next batch has the
  # same key but a new reference and must ignore the old timeout.
  def run(:stale) do
    {:producer_consumer, s, _} =
      BatcherStage.init(batch_size: 2, batch_timeout: 100, batcher: :demo)

    {:noreply, [], s} = BatcherStage.handle_events([message(1)], nil, s)
    old = receive do: ({:timeout, _, _} = t -> t)
    {:noreply, [full], s} = BatcherStage.handle_events([message(2), message(3)], nil, s)
    {:noreply, [], s} = BatcherStage.handle_info(old, s)
    {:noreply, [partial], s} = BatcherStage.handle_info(:cancel_consumers, s)
    finish(s, [full, partial])
  end

  def run(mode) do
    {:producer_consumer, s, _} =
      BatcherStage.init(batch_size: 2, batch_timeout: 100, batcher: :demo)

    {:noreply, [], s} = BatcherStage.handle_events([message(1)], nil, s)

    {:noreply, [{events, info}], s} =
      case mode do
        :size ->
          BatcherStage.handle_events([message(2)], nil, s)

        :flush ->
          BatcherStage.handle_info(:cancel_consumers, s)

        :expired ->
          # The timeout has arrived, but the stage handles cancellation first.
          receive do
          after
            200 -> BatcherStage.handle_info(:cancel_consumers, s)
          end

        :timeout ->
          receive do
            {:timeout, _, _} = t -> BatcherStage.handle_info(t, s)
          end
      end

    {:noreply, [], _} = BatcherStage.handle_info(:cancel_consumers, s)

    receive do
      {:timeout, _, _} -> :leftover
    after
      0 -> {info.trigger, Enum.map(events, & &1.data)}
    end
  end

  defp finish(s, batches) do
    {:noreply, [], _} = BatcherStage.handle_info(:cancel_consumers, s)

    receive do
      {:timeout, _, _} -> :leftover
    after
      0 ->
        for {messages, info} <- batches do
          true = info.size == length(messages)
          {info.batch_key, info.partition, info.trigger, Enum.map(messages, & &1.data)}
        end
    end
  end

  def observed(view), do: elem(view.result.c1, 1)

  def span(_event, _metadata, fun) do
    {result, _} = fun.()
    result
  end

  def label(_), do: :ok
end
