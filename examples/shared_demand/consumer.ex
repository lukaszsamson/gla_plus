# A consumer that has asked for two events, and publishers that send it
# what it still has room for. A publisher that looks and then sends keeps
# to the demand when it is alone. Two of them can both look before either
# has sent, and each sends two.
defmodule Example.Consumer do
  use GenServer

  # room: the events that may still come. history: what the consumer
  # asked for and what it was sent, newest first.
  def init(demand), do: {:ok, %{room: demand, history: [{:ask, :sub, demand}]}}

  def handle_call(:room, _from, state), do: {:reply, state.room, state}

  # room for up to n events, taken before they are sent
  def handle_call({:reserve, n}, _from, state) do
    granted = min(n, state.room)
    {:reply, granted, %{state | room: state.room - granted}}
  end

  def handle_cast({:events, ids}, state),
    do: {:noreply, received(ids, %{state | room: max(state.room - length(ids), 0)})}

  def handle_cast({:reserved_events, ids}, state), do: {:noreply, received(ids, state)}

  defp received(ids, state), do: %{state | history: [{:events, :sub, ids} | state.history]}
end

defmodule Example.Publisher do
  # Both send the events there is room for, in two rounds, and return
  # how many they sent in each.

  # the bug: looks, and then sends
  def publish(consumer, ids) do
    first = send_some(consumer, ids)
    {first, send_some(consumer, Enum.drop(ids, first))}
  end

  defp send_some(consumer, ids) do
    room = GenServer.call(consumer, :room)
    batch = Enum.take(ids, room)
    if batch != [], do: GenServer.cast(consumer, {:events, batch})
    length(batch)
  end

  # the repair: the consumer keeps the account, and room is taken in one call
  def publish_reserved(consumer, ids) do
    first = send_reserved(consumer, ids)
    {first, send_reserved(consumer, Enum.drop(ids, first))}
  end

  defp send_reserved(consumer, ids) do
    granted = GenServer.call(consumer, {:reserve, length(ids)})
    batch = Enum.take(ids, granted)
    if batch != [], do: GenServer.cast(consumer, {:reserved_events, batch})
    granted
  end
end

defmodule Example.ConsumerLaws do
  # (the state is nil before init/1 has returned)
  def history(view) do
    case view.state.consumer do
      nil -> []
      state -> :lists.reverse(state.history)
    end
  end

  # for cover_finally: both publishers sent something
  def both_sent(view), do: sent(view.result.pubA) and sent(view.result.pubB)

  defp sent({:ok, {first, second}}), do: first + second > 0
  defp sent(_), do: false
end
