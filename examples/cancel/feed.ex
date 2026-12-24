# A feed that knows who is subscribed, and a dispatcher that sends the
# events, so that a slow subscriber does not hold the feed up. An event
# the feed has given to the dispatcher can still be there when the feed
# confirms a cancellation.
#
# The argument says who confirms: :feed at once, :dispatcher after the
# events it was given before.
defmodule Example.Feed do
  use GenServer

  def init({mode, dispatcher, subscriber}), do: {:ok, {mode, dispatcher, subscriber}}

  def handle_cast({:publish, _event}, {_mode, _dispatcher, nil} = state), do: {:noreply, state}

  def handle_cast({:publish, event}, {_mode, dispatcher, subscriber} = state) do
    GenServer.cast(dispatcher, {:dispatch, subscriber, {:event, event}})
    {:noreply, state}
  end

  def handle_cast({:cancel, subscriber}, {mode, dispatcher, subscriber}) do
    case mode do
      :feed -> send(subscriber, :cancelled)
      :dispatcher -> GenServer.cast(dispatcher, {:dispatch, subscriber, :cancelled})
    end

    {:noreply, {mode, dispatcher, nil}}
  end

  # answered when the events published before have been sent
  def handle_call(:sync, _from, {_mode, dispatcher, _subscriber} = state),
    do: {:reply, GenServer.call(dispatcher, :sync), state}
end

defmodule Example.Dispatcher do
  use GenServer

  def init(_), do: {:ok, nil}

  def handle_cast({:dispatch, to, message}, state) do
    send(to, message)
    {:noreply, state}
  end

  # answered when everything it was given before has been sent
  def handle_call(:sync, _from, state), do: {:reply, :ok, state}
end

defmodule Example.Subscriber do
  use GenServer

  # what it saw, newest first
  def init(_), do: {:ok, []}

  def handle_info({:event, id}, seen), do: {:noreply, [{:events, :sub, [id]} | seen]}
  def handle_info(:cancelled, seen), do: {:noreply, [{:cancel, :sub} | seen]}
end

defmodule Example.FeedClients do
  def publish(feed, event), do: GenServer.cast(feed, {:publish, event})
  def cancel(feed, subscriber), do: GenServer.cast(feed, {:cancel, subscriber})

  # the same, one after the other: the event has been sent when the
  # subscription is cancelled
  def publish_then_cancel(feed, subscriber, event) do
    publish(feed, event)
    :ok = GenServer.call(feed, :sync)
    cancel(feed, subscriber)
  end
end

defmodule Example.FeedLaws do
  # (the state is nil before init/1 has returned)
  def history(view), do: :lists.reverse(view.state.reader || [])

  # for cover_finally: an event came, and then the confirmation
  def event_then_cancel(view), do: match?([{:events, _, _}, {:cancel, _}], history(view))
end
