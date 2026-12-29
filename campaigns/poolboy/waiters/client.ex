defmodule Campaign.Waiters do
  def run(pool, mode) do
    parent = self()
    base = :poolboy.checkout(pool, true, :infinity)
    extra = :poolboy.checkout(pool, true, :infinity)
    true = base != extra

    victim =
      spawn(fn ->
        send(parent, :attempt)

        case mode do
          :death ->
            :poolboy.checkout(pool, true, :infinity)
            receive do: (:never -> :ok)

          :timeout ->
            result = borrow(pool)
            send(parent, {:result, result})
            receive do: (:finish -> :ok)
        end
      end)

    ref = Process.monitor(victim)
    receive do: (:attempt -> :ok)
    :ok = :poolboy.checkin(pool, base)

    outcome =
      case mode do
        :death ->
          true = Process.exit(victim, :kill)
          receive do: ({:DOWN, ^ref, :process, ^victim, :killed} -> :killed)

        :timeout ->
          receive do: ({:result, result} -> result)
      end

    # The second loan remains held, so a lost grant blocks this retry.
    retry = :poolboy.checkout(pool, true, :infinity)
    true = retry != extra
    true = Process.alive?(retry)
    :full = :poolboy.checkout(pool, false, :infinity)

    if mode == :timeout do
      send(victim, :finish)
      receive do: ({:DOWN, ^ref, :process, ^victim, :normal} -> :ok)
    end

    :ok = :poolboy.checkin(pool, retry)
    :ok = :poolboy.checkin(pool, extra)
    {outcome, extra}
  end

  defp borrow(pool) do
    worker = :poolboy.checkout(pool, true, 0)
    :ok = :poolboy.checkin(pool, worker)
    :granted
  catch
    :exit, {:timeout, _} -> :cancelled
  end

  def queued(view) do
    # Require the victim itself to queue. The retry can also wait.
    case view.state.pool do
      {:state, _, _, {[{{pid, _}, _, _}], []}, _, _, _, _, _} -> pid != view.pids.c1
      _ -> false
    end
  end

  def settled(view) do
    {:state, _, workers, waiting, _, 1, overflow, 1, _} = view.state.pool
    {:ok, {_, survivor}} = view.result.c1

    waiting == {[], []} and overflow == 0 and
      (workers == {[], [survivor]} or workers == {[survivor], []})
  end

  def observed(view) do
    {:ok, {outcome, _}} = view.result.c1
    outcome
  end
end
