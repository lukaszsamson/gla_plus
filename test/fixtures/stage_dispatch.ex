defmodule Fix.DispatchSource do
  use GenStage

  def init(:partition) do
    opts = [partitions: [:a, :b], hash: fn n -> {n, if(n == 1, do: :b, else: :a)} end]
    {:producer, 1, dispatcher: {GenStage.PartitionDispatcher, opts}}
  end

  def init(mode) when mode in [:broadcast, :withhold],
    do: {:producer, 1, dispatcher: GenStage.BroadcastDispatcher}

  def init(:demand), do: {:producer, 1}

  def handle_demand(1, next), do: {:noreply, [next], next + 1}
end

defmodule Fix.DispatchSink do
  use GenStage

  def init(args), do: {:consumer, args}

  def handle_subscribe(:producer, _, from, {pid, id}) do
    {:manual, {pid, id, from}}
  end

  def handle_info(:ask, {_, _, from} = state) do
    GenStage.ask(from, 1)
    {:noreply, [], state}
  end

  def handle_events([n], _, {pid, id, _} = state) do
    send(pid, {id, n})
    {:noreply, [], state}
  end
end

defmodule Fix.Dispatch do
  # The source calls these through apply/3.
  def callbacks do
    [
      {Fix.DispatchSource, :handle_demand},
      {Fix.DispatchSink, :handle_info},
      {GenStage.DemandDispatcher, :ask},
      {GenStage.BroadcastDispatcher, :ask},
      {GenStage.PartitionDispatcher, :ask}
    ]
  end

  def pair(mode) do
    {:ok, source} = GenStage.start_link(Fix.DispatchSource, mode)
    a = consumer(source, :a)
    b = consumer(source, :b)
    send(a, :ask)
    if mode != :withhold, do: send(b, :ask)
    x = receive do: ({:a, value} -> value)
    y = if mode == :withhold, do: :none, else: receive(do: ({:b, value} -> value))
    {x, y}
  end

  defp consumer(source, id) do
    {:ok, sink} = GenStage.start_link(Fix.DispatchSink, {self(), id})
    {:ok, _} = GenStage.sync_subscribe(sink, to: source, partition: id, max_demand: 1)
    sink
  end

  def result(view), do: view.result.alice
end

defmodule Fix.DispatchMap do
  use GenStage

  def init(_), do: {:producer_consumer, nil, buffer_size: 1}

  def handle_subscribe(:producer, _, from, state) do
    GenStage.ask(from, 1)
    {:manual, state}
  end

  def handle_subscribe(:consumer, _, _, state), do: {:automatic, state}
  def handle_events([value], _, state), do: {:noreply, [value * 10], state}
end

defmodule Fix.StagePipeline do
  def init(owner) do
    spec = {:job, {__MODULE__, :job, [owner]}, :temporary, :brutal_kill, :worker, [__MODULE__]}
    ConsumerSupervisor.init([spec], strategy: :one_for_one)
  end

  def job(owner, event) do
    pid =
      spawn_link(fn ->
        send(owner, {:started, event})
        receive do: (:stop -> :ok)
      end)

    {:ok, pid}
  end

  def run do
    {:ok, producer} = GenStage.start_link(Fix.DispatchSource, :demand)
    {:ok, mapper} = GenStage.start_link(Fix.DispatchMap, [])
    {:ok, supervisor} = ConsumerSupervisor.start_link(__MODULE__, self())
    {:ok, _} = GenStage.sync_subscribe(supervisor, to: mapper, max_demand: 1)
    {:ok, _} = GenStage.sync_subscribe(mapper, to: producer, max_demand: 1)
    value = receive do: ({:started, n} -> n)
    {value, ConsumerSupervisor.count_children(supervisor).active}
  end

  def callbacks, do: [{__MODULE__, :job}, {__MODULE__, :init}]
end
