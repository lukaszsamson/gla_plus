Code.require_file("load.exs", __DIR__)

defmodule Campaign.WaiterTrial do
  def run(mode, order) do
    opts = [worker_module: Campaign.Pool, size: 1, max_overflow: 1]
    {:ok, pool} = :poolboy.start_link(opts, [])
    left = borrower(pool)
    base = granted(left)
    right = borrower(pool)
    extra = granted(right)
    true = base != extra
    {:full, 0, 1, 2} = :poolboy.status(pool)

    first = borrower(pool, if(mode == :timeout, do: 750, else: :infinity))
    queued(pool, first)
    live = borrower(pool)
    queued(pool, live)

    # Hold the pool only after it has accepted both requests. Check the
    # actual mailbox order before letting any handoff run.
    :ok = :sys.suspend(pool)

    events =
      try do
        case order do
          :before ->
            remove(first, mode)
            await(fn -> events(pool) == [:gone] end)
            release([left, right])

          :between ->
            release([left])
            remove(first, mode)
            await(fn -> events(pool) == [base, :gone] end)
            release([right])

          :after ->
            release([left, right])
            remove(first, mode)

          :grant ->
            release([left, right])
        end

        size = if mode == :normal, do: 2, else: 3
        await(fn -> length(events(pool)) == size end)
        events(pool)
      after
        :ok = :sys.resume(pool)
      end

    [a, b] = events -- [:gone]
    true = Enum.sort([a, b]) == Enum.sort([base, extra])
    survivor = granted(live)

    case order do
      :before ->
        [:gone, ^survivor, _] = events

      :between ->
        [^survivor, :gone, _] = events

      :after ->
        [_, ^survivor, :gone] = events

      :grant ->
        ^a = granted(first)
        ^b = survivor
        {:full, 0, 1, 2} = :poolboy.status(pool)
        release([first], :sync)
    end

    # Keep even the timed-out borrower alive. Its death must not be
    # needed to recover an expired grant.
    {:overflow, 0, 0, 1} = :poolboy.status(pool)
    [{:process, live_pid}] = monitors(pool)
    ^live_pid = elem(live, 0)
    true = Process.alive?(survivor)
    [retired] = [base, extra] -- [survivor]
    false = Process.alive?(retired)

    retry = :poolboy.checkout(pool, false)
    true = is_pid(retry) and Process.alive?(retry) and retry != survivor
    :full = :poolboy.checkout(pool, false)
    :ok = :poolboy.checkin(pool, retry)
    {:overflow, 0, 0, 1} = :poolboy.status(pool)
    false = Process.alive?(retry)
    release([live], :sync)
    {:ready, 1, 0, 0} = :poolboy.status(pool)
    [] = monitors(pool)
    ^survivor = :poolboy.checkout(pool, false)
    :ok = :poolboy.checkin(pool, survivor)
    {:ready, 1, 0, 0} = :poolboy.status(pool)
    for actor <- [left, right, live], do: finish(actor)
    if mode != :death, do: finish(first)
    :ok = :poolboy.stop(pool)
    :ok
  end

  defp borrower(pool, timeout \\ :infinity) do
    parent = self()

    spawn_monitor(fn ->
      try do
        worker = :poolboy.checkout(pool, true, timeout)
        send(parent, {:held, self(), worker})
        mode = receive do: ({:release, mode} -> mode)
        :ok = :poolboy.checkin(pool, worker)
        if mode == :sync, do: :poolboy.status(pool)
        send(parent, {:returned, self()})
      catch
        :exit, {:timeout, _} -> send(parent, {:expired, self()})
      end

      receive do: (:finish -> :ok)
      {:messages, []} = Process.info(self(), :messages)
      [] = monitors(self())
    end)
  end

  defp granted({pid, _}), do: receive(do: ({:held, ^pid, worker} -> worker))

  defp release(actors, mode \\ :paused) do
    for {pid, _} <- actors, do: send(pid, {:release, mode})
    for {pid, _} <- actors, do: receive(do: ({:returned, ^pid} -> :ok))
  end

  defp remove({pid, ref}, :death) do
    Process.exit(pid, :kill)
    receive do: ({:DOWN, ^ref, :process, ^pid, :killed} -> :ok)
  end

  defp remove({pid, _}, :timeout), do: receive(do: ({:expired, ^pid} -> :ok))

  defp finish({pid, ref}) do
    send(pid, :finish)
    receive do: ({:DOWN, ^ref, :process, ^pid, :normal} -> :ok)
  end

  defp monitors(pid), do: elem(Process.info(pid, :monitors), 1)
  defp queued(pool, {pid, _}), do: await(fn -> {:process, pid} in monitors(pool) end)

  defp events(pool) do
    {:messages, messages} = Process.info(pool, :messages)

    Enum.map(messages, fn
      {:"$gen_cast", {:checkin, worker}} -> worker
      {:"$gen_cast", {:cancel_waiting, _}} -> :gone
      {:DOWN, _, :process, _, :killed} -> :gone
    end)
  end

  defp await(test) do
    unless test.() do
      Process.sleep(1)
      await(test)
    end
  end
end

cases = for mode <- [:death, :timeout], order <- [:before, :between, :after], do: {mode, order}

for {mode, order} <- [{:normal, :grant} | cases] do
  :ok = Task.await(Task.async(fn -> Campaign.WaiterTrial.run(mode, order) end), 10_000)
  IO.puts("BEAM #{mode} #{order} passed")
end
