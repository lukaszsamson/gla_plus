defmodule Fix.Linearizable do
  def run(mode) do
    {:ok, agent} = Agent.start_link(fn -> 0 end)
    parent = self()
    spawn(fn -> send(parent, {:other, client(agent, mode)}) end)
    mine = client(agent, mode)
    receive do: ({:other, theirs} -> mine ++ theirs)
  end

  # Both clients stay alive through the last lookup so that there is
  # no unrecorded unregister when the winning process exits.
  def registry do
    {:ok, _} = Registry.start_link(keys: :unique, name: Fix.Linearizable.Registry)
    parent = self()

    other =
      spawn(fn ->
        send(parent, {:other, register(:bob)})
        receive do: (:done -> :ok)
      end)

    mine = register(:alice)

    receive do
      {:other, theirs} ->
        send(other, :done)
        mine ++ theirs
    end
  end

  defp register(who) do
    first = stamp()

    reply =
      case Registry.register(Fix.Linearizable.Registry, :key, who) do
        {:ok, _} -> :ok
        {:error, {:already_registered, _}} -> :taken
      end

    done = stamp()
    next = stamp()
    [{_, owner}] = Registry.lookup(Fix.Linearizable.Registry, :key)
    [{first, done, {:register, who}, reply}, {next, stamp(), :read, owner}]
  end

  defp client(agent, mode) when mode in [:pool, :leaky] do
    first = stamp()

    reply =
      Agent.get_and_update(agent, fn
        0 -> {:ok, if(mode == :leaky, do: 0, else: 1)}
        1 -> {:busy, 1}
      end)

    done = stamp()
    next = stamp()

    {op, result} =
      case reply do
        :ok -> {:checkin, Agent.update(agent, fn _ -> 0 end)}
        :busy -> {:read, Agent.get(agent, & &1)}
      end

    [{first, done, :checkout, reply}, {next, stamp(), op, result}]
  end

  defp client(agent, mode) do
    first = stamp()

    value =
      case mode do
        :atomic ->
          Agent.get_and_update(agent, fn n -> {n, n + 1} end)

        :split ->
          n = Agent.get(agent, & &1)
          Agent.update(agent, fn _ -> n + 1 end)
          n
      end

    done = stamp()
    next = stamp()
    read = Agent.get(agent, & &1)
    [{first, done, :increment, value}, {next, stamp(), :read, read}]
  end

  # A put with a timeout, then a read. A put that timed out may have
  # been applied (the agent has the message) or not yet. :pending
  # records it as an operation without an end; :omit leaves it out,
  # which is all a history of completed operations can say.
  def timed(record) do
    {:ok, agent} = Agent.start_link(fn -> 0 end)
    first = stamp()

    put =
      try do
        :ok = Agent.update(agent, fn _ -> 1 end, 10)
        {first, stamp(), {:put, 1}, :ok}
      catch
        :exit, {:timeout, _} -> {first, :pending, {:put, 1}}
      end

    next = stamp()
    read = Agent.get(agent, & &1, :infinity)
    ops = [{next, stamp(), :read, read}]

    case {record, put} do
      {:omit, {_, :pending, _}} -> ops
      _ -> [put | ops]
    end
  end

  # for cover_finally: the put timed out and the read saw it applied
  def applied_late(view), do: match?([{_, :pending, _}, {_, _, :read, 1}], history(view))

  defp stamp, do: :erlang.unique_integer([:monotonic, :positive])

  def history(view) do
    {:ok, ops} = view.result.runner
    ops
  end

  def step(_, {:put, value}), do: {:ok, value}
  def step(nil, {:register, who}), do: {:ok, who}
  def step(owner, {:register, _}), do: {:taken, owner}
  def step(0, :checkout), do: {:ok, 1}
  def step(1, :checkout), do: {:busy, 1}
  def step(1, :checkin), do: {:ok, 0}
  def step(0, :checkin), do: {:empty, 0}
  def step(n, :increment), do: {n, n + 1}
  def step(n, :read), do: {n, n}
end
