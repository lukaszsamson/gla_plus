# For a real node only (never part of a model): the unmodified Group
# (its whole supervision tree, one shard) on a `:peer` node, and member
# processes that join and register through Group's public functions.
# A member is known by a tag, which is its metadata.
defmodule Fix.GroupPeerRun do
  @compile {:no_warn_undefined, Group}
  @name :g

  def start(opts \\ []) do
    spec = {Group, [name: @name, shards: 1, log: false] ++ opts}
    {:ok, sup} = Supervisor.start_link([spec], strategy: :one_for_one)
    # (the caller is a short-lived process of `:peer.call`)
    Process.unlink(sup)
    :ok
  end

  # Starts a member that does `ops` in order ({:join, key}, {:leave, key},
  # {:register, key}, {:unregister, key}) and then waits. Returns what the
  # operations answered.
  def member(tag, ops) do
    parent = self()

    pid =
      spawn(fn ->
        results = Enum.map(ops, &op(&1, tag))
        send(parent, {:done, self(), results})
        loop(tag)
      end)

    :persistent_term.put({__MODULE__, tag}, pid)

    receive do
      {:done, ^pid, results} -> results
    after
      10_000 -> :timeout
    end
  end

  # one more operation of a member that waits
  def tell(tag, operation) do
    pid = :persistent_term.get({__MODULE__, tag})
    send(pid, {:op, self(), operation})

    receive do
      {:done, ^pid, result} -> result
    after
      10_000 -> :timeout
    end
  end

  defp loop(tag) do
    receive do
      {:op, from, operation} ->
        send(from, {:done, self(), op(operation, tag)})
        loop(tag)

      # (a member that traps exits keeps what it was sent)
      {:EXIT, _from, reason} ->
        :persistent_term.put({__MODULE__, :exit, tag}, reason)
        loop(tag)
    end
  end

  defp op(:trap_exits, _tag), do: Process.flag(:trap_exit, true)
  defp op({:join, key}, tag), do: Group.join(@name, key, %{tag: tag})
  defp op({:leave, key}, _tag), do: Group.leave(@name, key)
  defp op({:register, key}, tag), do: Group.register(@name, key, %{tag: tag})
  defp op({:unregister, key}, _tag), do: Group.unregister(@name, key)

  def kill(tag), do: Process.exit(:persistent_term.get({__MODULE__, tag}), :kill)
  def exit_signal(tag), do: :persistent_term.get({__MODULE__, :exit, tag}, nil)
  def alive?(tag), do: Process.alive?(:persistent_term.get({__MODULE__, tag}))

  # the tags of the members this node lists for the key
  def members(key) do
    Group.members(@name, key) |> Enum.map(fn {_pid, meta} -> meta.tag end) |> Enum.sort()
  end

  # the tag of the process this node has registered under the key
  def registered(key) do
    case Group.lookup(@name, key) do
      nil -> nil
      {_pid, meta} -> meta.tag
    end
  end

  def count(key), do: Group.member_count(@name, key)
end
