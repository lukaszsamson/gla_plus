Code.require_file("dispatch.ex", __DIR__)
Code.require_file("restart.ex", __DIR__)

defmodule PartitionBeam do
  # Registry chooses a partition by pid. Run the owner under a real pid
  # in the requested partition, without changing Registry or its hash.
  def start(bucket, work) do
    Enum.find_value(1..100, fn _ ->
      pid =
        spawn(fn ->
          receive do
            :run -> work.()
            :skip -> :ok
          end
        end)

      if :erlang.phash2(pid, 2) == bucket do
        send(pid, :run)
        pid
      else
        send(pid, :skip)
        nil
      end
    end) || raise "no pid for partition #{bucket}"
  end

  def restart(kind) do
    1 = :erlang.phash2(:topic, 2)
    parent = self()

    pid =
      start(1, fn ->
        value = Campaign.RegistryRestart.run(kind, &await_restart/1)
        :ok = Supervisor.stop(Campaign.Index)
        send(parent, {:result, self(), value})
      end)

    receive do
      {:result, ^pid, result} -> result
    after
      5000 -> raise "registry restart failed"
    end
  end

  defp await_restart(old) do
    true =
      Enum.any?(1..500, fn _ ->
        Process.sleep(2)
        children = Supervisor.which_children(Campaign.Index)

        length(children) == 2 and
          Enum.all?(children, fn {_, pid, _, _} ->
            is_pid(pid) and pid != old and Process.alive?(pid)
          end)
      end)
  end

  def one(from, to, parallel) do
    Task.await(
      Task.async(fn ->
        result = Campaign.Dispatch.run(from, to, parallel, &start/2)
        :ok = Supervisor.stop(Campaign.Index)
        result
      end)
    )
  end
end

for parallel <- [false, true], from <- [1, 0], to <- [0, 1] do
  allowed = Keyword.values(Campaign.Dispatch.expected(from, to, parallel))
  # Both orders are possible across partitions. A run need not hit the rarer one.
  trials = if parallel and from != to, do: 5000, else: 20

  counts =
    Enum.frequencies_by(1..trials, fn _ ->
      result = PartitionBeam.one(from, to, parallel)
      unless result in allowed, do: raise("unexpected dispatch result #{inspect(result)}")
      result
    end)

  IO.inspect(counts, label: "#{from} -> #{to}, parallel: #{parallel}")
end

for {kind, expected} <- [unique: :registered_again, duplicate: :retained] do
  ^expected = PartitionBeam.restart(kind)
  IO.puts("#{kind} after partition 0 died: #{expected}")
end
