defmodule Delivery.Source do
  use GenStage

  def init(owner), do: {:producer, {owner, 0, []}, buffer_size: 2}

  # The jobs arrive externally. Count the demand passed to the producer
  # callback, which can differ from the sum of consumer asks.
  def handle_demand(n, {owner, total, history}) do
    if total == 0, do: send(owner, :ready)
    {:noreply, [], {owner, total + n, history}}
  end

  def handle_info({:emit, jobs}, {owner, total, history}) do
    {:noreply, jobs, {owner, total, history ++ [total]}}
  end

  def handle_call(:demand, _from, {_, total, history} = state),
    do: {:reply, {history, total}, [], state}
end

defmodule Delivery.Sink do
  use GenStage

  def init(args), do: {:consumer, args}

  def handle_subscribe(:producer, _, from, {owner, mode}) do
    :ok = GenStage.ask(from, 1)
    if mode != :original, do: replace(mode, from)
    {:manual, {owner, from, []}}
  end

  # All messages in each replacement sequence come from the same
  # consumer, including cancellation after its last ask or emission.
  defp replace(:drain, from) do
    :ok = GenStage.ask(from, 1)
    :ok = GenStage.cancel(from, :done)
  end

  defp replace({:recover, tag}, {source, _} = from) do
    send(source, {:emit, [:job_a]})
    next = if tag == :live, do: from, else: {source, tag}
    :ok = GenStage.ask(next, 1)
    send(source, {:emit, [:job_b]})
    :ok = GenStage.cancel(from, :done)
  end

  def handle_info(:retire, {owner, from, _} = state) do
    :ok = GenStage.cancel(from, :retire)
    send(owner, :requested)
    {:noreply, [], state}
  end

  def handle_events(jobs, from, {owner, from, seen}) do
    {:noreply, [], {owner, from, seen ++ jobs}}
  end

  def handle_cancel({:cancel, reason}, from, {owner, from, jobs} = state) do
    send(owner, {:finished, from, reason, jobs})
    {:noreply, [], state}
  end
end

defmodule Delivery.Swap do
  alias Delivery.{Source, Sink}

  def callbacks do
    [
      {Source, :handle_demand},
      {Source, :handle_info},
      {Source, :handle_call},
      {Sink, :handle_info},
      {Sink, :handle_cancel},
      {Sink, :handle_events},
      {GenStage.DemandDispatcher, :ask},
      {GenStage.DemandDispatcher, :cancel}
    ]
  end

  def run(mode) do
    {:ok, producer} = GenStage.start(Source, self())
    {original, old} = subscribe(producer, :original)
    receive do: (:ready -> :ok)
    if mode in [:before, :duplicate], do: emit(producer, mode)
    send(original, :retire)
    receive do: (:requested -> :ok)
    if mode == :race, do: emit(producer, mode)
    first = finish(original, producer, old, :retire)
    if mode == :after, do: emit(producer, mode)

    # The driver's buffer query follows its own emission at the producer.
    backlog = GenStage.estimate_buffered_count(producer)

    replacement =
      case mode do
        :recover -> {:recover, :live}
        :stale -> {:recover, old}
        _ -> :drain
      end

    {consumer, fresh} = subscribe(producer, replacement)
    true = original != consumer and old != fresh
    second = finish(consumer, producer, fresh, :done)
    left = GenStage.estimate_buffered_count(producer)
    demand = GenStage.call(producer, :demand)
    :ok = GenServer.stop(producer)
    {first, backlog, second, left, demand}
  end

  defp emit(producer, mode) do
    jobs = if mode == :duplicate, do: [:job_a, :job_a], else: [:job_a, :job_b]
    send(producer, {:emit, jobs})
    if mode in [:before, :duplicate], do: GenStage.estimate_buffered_count(producer)
  end

  defp subscribe(producer, mode) do
    {:ok, sink} = GenStage.start(Sink, {self(), mode})
    {:ok, ref} = GenStage.sync_subscribe(sink, to: producer, cancel: :temporary, max_demand: 1)
    {sink, ref}
  end

  defp finish(sink, producer, ref, reason) do
    receive do
      {:finished, {^producer, ^ref}, ^reason, jobs} ->
        :ok = GenServer.stop(sink)
        jobs
    end
  end

  def observed(view), do: elem(view.result.c1, 1)

  def once(view) do
    {first, _, second, _, _} = observed(view)
    first ++ second == [:job_a, :job_b]
  end
end
