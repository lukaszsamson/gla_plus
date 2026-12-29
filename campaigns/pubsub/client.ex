defmodule Campaign.LocalPubSub do
  alias Campaign.Bus
  alias Phoenix.PubSub

  def run(mode) do
    {:ok, _} =
      Registry.start_link(
        name: Bus,
        keys: :duplicate,
        partitions: 1,
        meta: [pubsub: {Phoenix.PubSub.PG2, Bus.Adapter, PubSub}]
      )

    exercise(mode)
  end

  defp exercise(:duplicates) do
    :ok = PubSub.subscribe(Bus, "room")
    :ok = PubSub.subscribe(Bus, "room")
    :ok = PubSub.subscribe(Bus, "other")
    :ok = PubSub.local_broadcast(Bus, "room", :first)
    :ok = PubSub.unsubscribe(Bus, "room")
    [] = Registry.lookup(Bus, "room")
    :ok = PubSub.local_broadcast(Bus, "room", :removed)
    :ok = PubSub.local_broadcast(Bus, "other", :kept)
    drain([])
  end

  defp exercise(:from) do
    parent = self()
    :ok = PubSub.subscribe(Bus, "room")
    :ok = PubSub.subscribe(Bus, "room")

    peer =
      spawn(fn ->
        :ok = PubSub.subscribe(Bus, "room")
        send(parent, :ready)
        receive do: (:read -> send(parent, {:seen, drain([])}))
      end)

    receive do: (:ready -> :ok)
    :ok = PubSub.local_broadcast_from(Bus, parent, "room", :from_parent)
    :ok = PubSub.local_broadcast_from(Bus, peer, "room", :from_peer)
    :ok = PubSub.unsubscribe(Bus, "room")
    [{^peer, nil}] = Registry.lookup(Bus, "room")
    :ok = PubSub.local_broadcast(Bus, "room", :after_remove)
    send(peer, :read)
    receive do: ({:seen, seen} -> {drain([]), seen})
  end

  defp exercise(:death) do
    parent = self()
    :ok = PubSub.subscribe(Bus, "room")

    peer =
      spawn(fn ->
        :ok = PubSub.subscribe(Bus, "room")
        :ok = PubSub.subscribe(Bus, "room")
        :ok = PubSub.subscribe(Bus, "private")
        send(parent, :ready)
        receive do: (:never -> :ok)
      end)

    receive do: (:ready -> :ok)
    3 = length(Registry.lookup(Bus, "room"))
    [{^peer, nil}] = Registry.lookup(Bus, "private")

    ref = Process.monitor(peer)
    Process.exit(peer, :kill)
    receive do: ({:DOWN, ^ref, :process, ^peer, :killed} -> :ok)

    await_cleanup(peer)
    [{^parent, nil}] = Registry.lookup(Bus, "room")
    [] = Registry.lookup(Bus, "private")
    :ok = PubSub.local_broadcast(Bus, "room", :survived)
    drain([])
  end

  defp exercise(order) when order in [:inflight, :remove_first, :dispatch_first] do
    :ok = PubSub.subscribe(Bus, "room", sender: {__MODULE__, :hold})
    parent = self()

    publisher =
      spawn(fn ->
        if order == :remove_first do
          receive do: (:go -> :ok)
        end

        :ok = PubSub.local_broadcast(Bus, "room", :pending)
        send(parent, :done)
      end)

    # Only the BEAM controls force an order. In the model the publisher
    # can enter dispatch on either side of unsubscribe.
    if order == :dispatch_first do
      receive do: (:held -> :ok)
    end

    :ok = PubSub.unsubscribe(Bus, "room")
    [] = Registry.lookup(Bus, "room")

    if order == :remove_first, do: send(publisher, :go)
    if order == :dispatch_first, do: send(publisher, :release)
    finish(publisher)
  end

  # DOWN and the partition's EXIT go to different processes. The partition
  # takes the pid's keys before deleting the topic entries. Once the keys
  # disappear, wait for the handler to finish before checking both topics.
  defp await_cleanup(peer) do
    keys = Registry.keys(Bus, peer)
    :ok = GenServer.call(Bus.PIDPartition0, :sync)
    if keys != [], do: await_cleanup(peer)
  end

  # A single publisher sends both the payload and :done.
  defp finish(publisher) do
    receive do
      :held ->
        send(publisher, :release)
        finish(publisher)

      :done ->
        drain([])
    end
  end

  def send(pid, :hold, message, nil) do
    send(pid, :held)
    receive do: (:release -> send(pid, message))
    :sent
  end

  defp drain(seen) do
    receive do
      message -> drain([message | seen])
    after
      0 -> Enum.reverse(seen)
    end
  end

  def barrier(view), do: view.result.c1 == {:ok, []}
  def observed(view), do: elem(view.result.c1, 1)
end
