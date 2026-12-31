defmodule Campaign.FinchGate do
  # The head waiter and the borrower both have a live request.
  def queued(pool) do
    if map_size(:sys.get_state(pool).requests) != 2, do: queued(pool)
  end

  # Let the blocked waiter and the pool exchange messages before the
  # holder continues. The same state assertions follow on both runtimes.
  def quiet(_pool), do: Process.sleep(1)

  def start_telemetry(_, _), do: 0
  def now, do: 0
  def now(_), do: 0
end

defmodule Campaign.FinchClient do
  alias Finch.HTTP1.{Pool, PoolMetrics}
  @name Campaign.FinchRegistry
  @address {:http, "127.0.0.1", 80}
  @request Finch.build(:get, "http://127.0.0.1/")

  def start do
    {:ok, registry} = Registry.start_link(keys: :duplicate, name: @name)
    opts = %{conn_opts: [], conn_max_idle_time: :infinity, pool_max_idle_time: :infinity}
    {:ok, pool} = Pool.start_link({@address, @name, 1, opts, :infinity, true, 1})
    {registry, pool}
  end

  def run(mode) do
    {_, pool} = start()
    use_pool(pool, mode)
  end

  def use_pool(pool, mode) do
    me = self()

    next =
      checkout(pool, fn ->
        {pid, ref} = waiter(pool, me, mode)
        Campaign.FinchGate.queued(pool)
        state = :sys.get_state(pool)
        [{^pid, _}] = :queue.to_list(state.queue)
        2 = map_size(state.requests)
        {1, 0} = metrics()

        case mode do
          :cancel ->
            :ok = Pool.cancel_async_request({Pool, pid})
            receive do: ({:DOWN, ^ref, :process, ^pid, :shutdown} -> :cancelled)

          :queued ->
            kill(pid, ref)
            :unserved

          _ ->
            {pid, ref}
        end
      end)

    # The holder's checkin is asynchronous. Let the waiter die before
    # or after its callback starts, then require another successful loan.
    result =
      case next do
        {pid, ref} ->
          if mode == :granted do
            receive do: (:granted -> :ok)
            kill(pid, ref)
            :served
          else
            kill(pid, ref)

            receive do
              :granted -> :served
            after
              0 -> :unserved
            end
          end

        other ->
          other
      end

    {1, 0} = checkout(pool, fn -> metrics() end)
    state = :sys.get_state(pool)
    true = :queue.is_empty(state.queue)
    0 = map_size(state.requests)
    0 = map_size(state.monitors)
    {result, metrics()}
  end

  # Finch's asynchronous request must still be waiting for a slot
  # when cancelled. It never needs a transport.
  defp waiter(pool, _, :cancel) do
    {Pool, pid} = Pool.async_request(pool, @request, @name, pool_timeout: :infinity)
    {pid, Process.monitor(pid)}
  end

  defp waiter(pool, holder, _) do
    spawn_monitor(fn ->
      checkout(pool, fn ->
        send(holder, :granted)
        receive do: (:never -> :ok)
      end)
    end)
  end

  defp kill(pid, ref) do
    true = Process.exit(pid, :kill)
    receive do: ({:DOWN, ^ref, :process, ^pid, :killed} -> :ok)
  end

  # Finch starts connections lazily. Return a closed slot to exercise
  # removal and replacement without opening a socket.
  defp checkout(pool, fun) do
    NimblePool.checkout!(
      pool,
      :checkout,
      fn _, {:fresh, %{mint: nil}, _} ->
        {fun.(), :closed}
      end,
      :infinity
    )
  end

  defp metrics do
    {:ok, status} = PoolMetrics.get_pool_status(@name, @address, 1)
    {status.in_use_connections, status.available_connections}
  end

  # The worker state in NimblePool's request record denotes an actual
  # loan. A pending command is still waiting for a worker.
  def active(view) do
    for %{worker: Pool, requests: requests} <- Map.values(view.states),
        {pid, _, :state, _} <- Map.values(requests),
        do: pid
  end

  def at_capacity(view), do: length(active(view)) == 1

  def never_granted(view) do
    {result, _} = observed(view)
    result != :served
  end

  def observed(view) do
    {:ok, result} = view.result.holder
    result
  end
end
