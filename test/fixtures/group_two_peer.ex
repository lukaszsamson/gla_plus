# For a real node only (never part of a model), beside
# Fix.GroupPeerRun: what test/step94_group_two_shards_test.exs needs to
# put two real nodes into the order of a run the checker found.
defmodule Fix.GroupTwoPeer do
  @compile {:no_warn_undefined, [Group.Replica, Fix.GroupPeerRun]}

  # Suspends the shard of this node until `release/0`: it takes no
  # message meanwhile, as a shard that is busy does not. (A process of
  # its own holds the suspension; it would end with a caller that ends.)
  def hold do
    shard = Process.whereis(Group.Replica.shard_name(:g, 0))
    parent = self()

    holder =
      spawn(fn ->
        true = :erlang.suspend_process(shard)
        send(parent, :held)

        receive do
          :release -> :erlang.resume_process(shard)
        end
      end)

    :persistent_term.put({__MODULE__, :holder}, holder)

    receive do
      :held -> :ok
    after
      5_000 -> :timeout
    end
  end

  def release do
    send(:persistent_term.get({__MODULE__, :holder}), :release)
    :ok
  end

  # Group is started and a member joins at once
  def start_and_join(opts, tag, key) do
    :ok = Fix.GroupPeerRun.start(opts)
    Fix.GroupPeerRun.member(tag, [{:join, key}])
  end
end
