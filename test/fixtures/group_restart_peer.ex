# For a real node only (never part of a model), beside Fix.GroupPeerRun:
# what test/step97_group_restart_test.exs needs to end a process of a
# running Group under its own supervisor and to see what was started in
# its place.
defmodule Fix.GroupRestartPeer do
  @compile {:no_warn_undefined, [Group.Replica, Group.Replica.Data, Fix.GroupPeerRun]}
  @name :g

  def shard, do: Process.whereis(Group.Replica.shard_name(@name, 0))
  def data, do: Process.whereis(Group.Replica.Data.data_name(@name))

  # {the shard, Data, the generation}; nil while one of them is not there
  def instance do
    with shard when is_pid(shard) <- shard(),
         data when is_pid(data) <- data() do
      {shard, data, Group.Replica.Data.generation(@name)}
    else
      _ -> nil
    end
  rescue
    # (the table of the generation is Data's, and can be gone)
    ArgumentError -> nil
  end

  # Kills the shard (:shard) or Data (:data) and waits until a shard that
  # is another process is registered and answers. Returns `instance/0`
  # before and after.
  def kill(which) do
    {shard, data, _generation} = before = instance()
    Process.exit(if(which == :shard, do: shard, else: data), :kill)
    {before, wait_for_new_shard(shard, 200)}
  end

  # the same, and a member joins at once
  def kill_and_join(which, tag, key) do
    {before, now} = kill(which)
    {before, now, Fix.GroupPeerRun.member(tag, [{:join, key}])}
  end

  defp wait_for_new_shard(_old, 0), do: :timeout

  defp wait_for_new_shard(old, tries) do
    case instance() do
      {shard, _data, _generation} = now when shard != old ->
        # (it has left init/1 when it answers)
        _ = :sys.get_state(shard)
        now

      _ ->
        Process.sleep(10)
        wait_for_new_shard(old, tries - 1)
    end
  end
end
