defmodule Campaign.Failures do
  alias Broadway.Message
  alias Broadway.Topology.{ProcessorStage, Subscriber, Terminator}

  def message(owner, attempt) do
    %Message{data: :job, acknowledger: {__MODULE__, owner, attempt}}
  end

  def handle_message(:default, %Message{data: :job, acknowledger: {_, owner, n}} = msg, owner) do
    send(owner, {:effect, self(), n})
    msg
  end

  # This is the real callback invoked by Broadway.Acknowledger. A receipt
  # means the send happened, even if the worker dies before ack/3 returns.
  @behaviour Broadway.Acknowledger
  @impl true
  def ack(owner, [%Message{data: :job, status: :ok, acknowledger: {_, owner, n}}], []) do
    send(owner, {:before_ack, self(), n})
    command = receive do: ({:release, command} -> command)
    send(owner, {:ack, self(), n})
    if command == :confirm, do: send(owner, {:published, self()})
    receive do: (:return -> :ok)
  end

  # One simulated source, at most one explicit retry of the same job.
  def run(mode), do: deliver(mode, &attempt/2)

  def deliver(mode, attempt) do
    first = attempt.(mode, 1)

    case first do
      {1, :unacked} when mode in [:retry, :race, :after_ack] -> [first, attempt.(:drain, 2)]
      _ -> [first]
    end
  end

  defp attempt(mode, n) do
    owner = self()
    {worker, ref} = spawn_monitor(fn -> process(owner, n) end)
    ^worker = ready(n)

    # The driver stands in for the first stage. No demand or producer
    # cancellation here. The real Terminator waits for this worker.
    {stopper, mon} =
      spawn_monitor(fn ->
        {:ok, state} = Terminator.init(first: [owner], producers: [], last: [worker])
        :ok = Terminator.terminate(:shutdown, state)
      end)

    receive do: (:will_terminate -> :ok)
    resolve(worker, mode)
    if mode == :drain, do: send(worker, {:cancel, stopper})
    receive do: ({:DOWN, ^mon, :process, ^stopper, :normal} -> :ok)

    if mode == :drain do
      send(worker, :stop)
      receive do: ({:DOWN, ^ref, :process, ^worker, :normal} -> :ok)
    else
      receive do: ({:DOWN, ^ref, :process, ^worker, :killed} -> :ok)
    end

    receipt(worker, n)
  end

  def ready(n) do
    worker = receive do: ({:effect, pid, ^n} -> pid)
    receive do: ({:before_ack, ^worker, ^n} -> worker)
  end

  def resolve(worker, :drain) do
    send(worker, {:release, :go})
    send(worker, :return)
  end

  def resolve(worker, :after_ack) do
    send(worker, {:release, :confirm})
    receive do: ({:published, ^worker} -> :ok)
    Process.exit(worker, :kill)
  end

  def resolve(worker, :race) do
    send(worker, {:release, :go})
    Process.exit(worker, :kill)
  end

  def resolve(worker, mode) when mode in [:drop, :retry], do: Process.exit(worker, :kill)

  # Both drivers wait for DOWN first. The worker itself sends the ack,
  # so a missing receipt here cannot still be in transit.
  def receipt(worker, n) do
    receive do
      {:ack, ^worker, ^n} -> {n, :acked}
    after
      0 -> {n, :unacked}
    end
  end

  defp process(owner, n) do
    {:consumer, state, []} =
      ProcessorStage.init(
        type: :consumer,
        module: __MODULE__,
        processor_key: :default,
        context: owner,
        batchers: :none
      )

    {:noreply, [], _} = ProcessorStage.handle_events([message(owner, n)], nil, state)
    terminator = receive do: ({:cancel, pid} -> pid)
    {:noreply, [], _} = Subscriber.handle_info(:cancel_consumers, %{terminator: terminator})
    receive do: (:stop -> :ok)
  end

  def acknowledged(view), do: Enum.any?(observed(view), fn {_, status} -> status == :acked end)
  def single_effect(view), do: length(observed(view)) == 1

  def span(_event, _metadata, fun), do: elem(fun.(), 0)
  def label(_), do: :ok
  def observed(view), do: elem(view.result.c1, 1)
end
