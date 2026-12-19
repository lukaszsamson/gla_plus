defmodule Fix.Replicas do
  @moduledoc false
  # A value replicated on two servers. Each key has a version; a put
  # makes the next one, and the replicas push their entries to each
  # other at any moment, where the newer version of a key wins.
  #
  # :forget removes a key by deleting it: an older copy that the other
  #   replica pushes back is taken as new, and the removed version is
  #   there again.
  # :tombstone removes a key by writing a newer version that says it is
  #   gone, which an older copy cannot win against.
  use GenServer

  def init(mode), do: {:ok, {mode, %{}}}

  def handle_call({:put, key}, _from, {mode, entries}) do
    version = version_of(entries, key) + 1
    {:reply, version, {mode, Map.put(entries, key, {version, :live})}}
  end

  def handle_call({:remove, key}, _from, {mode, entries}) do
    case Map.get(entries, key) do
      {version, :live} ->
        entries =
          if mode == :forget,
            do: Map.delete(entries, key),
            else: Map.put(entries, key, {version + 1, :gone})

        {:reply, [{key, version}], {mode, entries}}

      _ ->
        {:reply, [], {mode, entries}}
    end
  end

  # A read of the version of a key. With at_least above what this
  # replica has, it first takes the entries of the peer: a session that
  # has seen a version never reads an older one here.
  def handle_call({:read, key, at_least, peer}, _from, {mode, entries}) do
    entries =
      if version_of(entries, key) < at_least,
        do: merge(entries, GenServer.call(peer, :entries)),
        else: entries

    {:reply, version_of(entries, key), {mode, entries}}
  end

  def handle_call(:entries, _from, {_mode, entries} = state), do: {:reply, entries, state}

  def handle_info({:push, to}, {_mode, entries} = state) do
    send(to, {:merge, entries})
    {:noreply, state}
  end

  def handle_info({:merge, theirs}, {mode, entries}),
    do: {:noreply, {mode, merge(entries, theirs)}}

  defp merge(mine, theirs), do: Map.merge(mine, theirs, fn _key, a, b -> newer(a, b) end)

  defp newer({va, _} = a, {vb, _} = b), do: if(vb > va, do: b, else: a)

  defp version_of(entries, key) do
    case Map.get(entries, key) do
      {version, _} -> version
      nil -> 0
    end
  end

  ## The clients

  # puts the key on one replica and removes it there: what it removed
  def put_and_remove(replica, key) do
    _version = GenServer.call(replica, {:put, key})
    GenServer.call(replica, {:remove, key})
  end

  # one round of anti-entropy, each way
  def sync(a, b) do
    send(a, {:push, b})
    send(b, {:push, a})
    :ok
  end

  def push(from, to) do
    send(from, {:push, to})
    :ok
  end

  def put_twice(replica, key) do
    a = GenServer.call(replica, {:put, key})
    b = GenServer.call(replica, {:put, key})
    [a, b]
  end

  # Reads the key from one replica and then from the other. :any reads
  # whatever the second has; :session asks it for at least the version
  # seen first. Returns {reader, key, version} in the order read.
  def reader(first, second, key, how) do
    seen = GenServer.call(first, {:read, key, 0, second})
    at_least = if how == :session, do: seen, else: 0
    then = GenServer.call(second, {:read, key, at_least, first})
    [{:reader, key, seen}, {:reader, key, then}]
  end

  ## What the laws are given

  def withdrawn(view) do
    case Map.get(view.result, :writer) do
      {:ok, removed} -> removed
      _ -> []
    end
  end

  # the versions that are there on the replica the key was removed at
  def present(view) do
    case view.state.ra do
      nil -> []
      {_mode, entries} -> for {key, {version, :live}} <- Map.to_list(entries), do: {key, version}
    end
  end

  def reads(view) do
    case Map.get(view.result, :reader) do
      {:ok, reads} -> reads
      _ -> []
    end
  end

  # for cover_finally: the key was removed / the second read came from
  # a replica that had something
  def removed_some(view), do: withdrawn(view) != []
  def read_newer(view), do: match?([{_, _, 2}, _], reads(view))
end
