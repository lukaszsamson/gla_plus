defmodule Campaign.Pipeline do
  use GenStage
  @behaviour Broadway.Producer
  alias Campaign.Failures

  @impl true
  def init(owner), do: {:producer, owner}

  @impl true
  def handle_demand(_, owner), do: {:noreply, [], owner}

  @impl true
  def prepare_for_draining(owner) do
    send(owner, :draining)
    {:noreply, [], owner}
  end

  def run(mode), do: Failures.deliver(mode, &attempt/2)

  defp attempt(mode, n) do
    {:ok, tree} =
      Broadway.start_link(Failures,
        name: __MODULE__,
        context: self(),
        producer: [module: {__MODULE__, self()}, concurrency: 1],
        processors: [default: [concurrency: 1, max_demand: 1]]
      )

    :ok = Broadway.push_messages(__MODULE__, [Failures.message(self(), n)])
    worker = Failures.ready(n)
    ref = Process.monitor(worker)
    %{terminator: name} = :sys.get_state(tree)
    terminator = GenServer.whereis(name)
    mon = Process.monitor(terminator)
    stop = Task.async(fn -> Broadway.stop(__MODULE__) end)
    receive do: (:draining -> :ok)
    # Wait until the terminator is watching the original worker. This
    # excludes a restart racing with lookup of its registered name.
    await_monitor(worker, terminator)
    Failures.resolve(worker, mode)
    :ok = Task.await(stop)
    false = Process.alive?(tree)
    receive do: ({:DOWN, ^mon, :process, ^terminator, :shutdown} -> :ok)
    reason = if mode == :drain, do: :shutdown, else: :killed
    receive do: ({:DOWN, ^ref, :process, ^worker, ^reason} -> :ok)
    Failures.receipt(worker, n)
  end

  defp await_monitor(worker, terminator) do
    {:monitored_by, watchers} = Process.info(worker, :monitored_by)

    unless terminator in watchers do
      Process.sleep(1)
      await_monitor(worker, terminator)
    end
  end
end
