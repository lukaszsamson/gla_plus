# For a real node only (never part of a model), beside Fix.GroupPeerRun
# and Fix.GroupRestartPeer: what
# test/step104_group_published_issues_test.exs needs of a named cluster
# through Group's public functions.
defmodule Fix.GroupIssuePeer do
  @compile {:no_warn_undefined, [Group, Group.Replica]}
  @name :g

  def connect(cluster), do: Group.connect(@name, cluster)

  # A process that joins `key` in `cluster` with the tag as its metadata
  # and then waits. Returns what the join answered.
  def member(tag, cluster, key) do
    parent = self()

    pid =
      spawn(fn ->
        send(parent, {:joined, self(), Group.join(@name, key, %{tag: tag}, cluster: cluster)})
        receive do: (:never -> :ok)
      end)

    receive do
      {:joined, ^pid, answer} -> answer
    after
      10_000 -> :timeout
    end
  end

  # the tags of the members this node lists for the key in the cluster
  def members(cluster, key) do
    Group.members(@name, key, cluster: cluster)
    |> Enum.map(fn {_pid, meta} -> meta.tag end)
    |> Enum.sort()
  end

  # the nodes this node routes the cluster to (`Group.nodes/2`)
  def routes(cluster), do: Enum.sort(Group.nodes(@name, cluster))

  def shard, do: Process.whereis(Group.Replica.shard_name(@name, 0))

  ## issue 33

  # Group under its own supervisors, as Fix.GroupPeerRun.start/1, with
  # the number of shards among `opts`
  def start(opts) do
    spec = {Group, [name: @name, log: false] ++ opts}
    {:ok, sup} = Supervisor.start_link([spec], strategy: :one_for_one)
    Process.unlink(sup)
    :ok
  end

  # `Group.connect/2` by a process of its own (the caller goes on while
  # the shard does not answer); `connected/0` says what it answered
  def connect_async(cluster) do
    spawn(fn -> :persistent_term.put({__MODULE__, :connected}, Group.connect(@name, cluster)) end)
    :ok
  end

  def connected, do: :persistent_term.get({__MODULE__, :connected}, nil)

  # a key of the default cluster that shard `index` of `shards` has
  def key_of_shard(index, shards) do
    Enum.find(Enum.map(1..100, &"room#{&1}"), fn key ->
      Group.Replica.shard_index_for(nil, key, shards) == index
    end)
  end

  # Shard 0 takes no message until `release/0`, and takes them in the
  # order they came in afterwards. (`:sys.suspend/1`, not
  # `:erlang.suspend_process/1`: on OTP 29 a timer's message to a process
  # suspended that way is put in its queue only when it is resumed,
  # behind what was sent meanwhile; on OTP 27 and 28 when the timer
  # fires. The sequence of issue 33 needs the timer's message ahead of
  # the request that is sent later.)
  def hold, do: :sys.suspend(shard())
  def release, do: :sys.resume(shard())

  # how many messages wait for shard 0
  def waiting do
    {:message_queue_len, n} = Process.info(shard(), :message_queue_len)
    n
  end

  # The copy of Group that the test compiles sends no heartbeat from
  # shard `index` while this is set (as if none were delivered).
  def no_heartbeats(index), do: :persistent_term.put(:gla_no_heartbeats, index)
  def heartbeats, do: :persistent_term.erase(:gla_no_heartbeats)

  # what shard 0 has of its discovery of `node`:
  # {probe epoch, is a probe pending, has it the peer's shard}
  def discovery(node) do
    state = :sys.get_state(shard())

    {Map.get(state.peer_probe_epochs, node, 0), Map.has_key?(state.pending_peer_probes, node),
     Map.has_key?(state.remote_shards, node)}
  end

  # The copy of Group that the test compiles kills shard 0 once, between
  # `Data.put_remote_cluster_epochs/7` and `Data.add_cluster_node/3`,
  # when this is set.
  def die_between_the_two_writes, do: :persistent_term.put(:gla_die_between, true)
  def died?, do: :persistent_term.get(:gla_die_between, false) == false
end
