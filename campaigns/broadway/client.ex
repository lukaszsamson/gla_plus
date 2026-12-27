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

  def observed(view), do: elem(view.result.c1, 1)

  def span(_event, _metadata, fun) do
    {result, _} = fun.()
    result
  end

  def label(_), do: :ok
end
