Code.require_file("entries.ex", __DIR__)
alias Campaign.{Entries, Index}

run = fn n ->
  Process.flag(:trap_exit, true)

  for expected <- [:late, :empty] do
    owner = self()
    # The model explores both orders without a gate.
    step = fn
      :dispatch when expected == :empty ->
        send(owner, {:waiting, self()})
        receive do: (:go -> :ok)

      :removed when expected == :empty ->
        receive do
          {:waiting, pid} -> send(pid, :go)
        after
          5000 -> raise "no dispatcher"
        end

      :remove when expected == :late ->
        receive do
          {:snapshot, _} = msg -> send(owner, msg)
        after
          5000 -> raise "no callback"
        end

      _ ->
        :ok
    end

    ^expected = Entries.run(:dispatch, n, step)
    Supervisor.stop(Index)
  end

  {[:a, :b], [:a, :b]} = Entries.run(:duplicates, n, fn _ -> :ok end)
  Supervisor.stop(Index)

  [] =
    Entries.run(:reclaim, n, fn
      {:registered, pid} ->
        :ok = :sys.suspend(pid)

      {:reclaimed, pid} ->
        :ok = :sys.resume(pid)
        :sys.get_state(pid)
    end)

  Supervisor.stop(Index)
  :undefined = Entries.run(:replace, n, fn _ -> :ok end)
  Supervisor.stop(Index)

  # A unique Registry restarts every partition when one dies. An owner
  # trapping exits survives but must register again.
  {:ok, sup} = Registry.start_link(keys: :unique, partitions: n, name: Index)
  {:ok, partition} = Registry.register(Index, :item, :before)
  ids = fn -> for {_, pid, _, _} <- Supervisor.which_children(sup), do: pid end
  before = ids.()
  Process.exit(partition, :kill)

  receive do
    {:EXIT, ^partition, :killed} -> :ok
  after
    5000 -> raise "partition did not exit"
  end

  true =
    Enum.any?(1..500, fn _ ->
      Process.sleep(5)
      after_restart = ids.()
      length(after_restart) == n and Enum.all?(after_restart, &(is_pid(&1) and &1 not in before))
    end)

  [] = Registry.lookup(Index, :item)
  {:ok, _} = Registry.register(Index, :item, :after)
  me = self()
  [{^me, :after}] = Registry.lookup(Index, :item)
  Supervisor.stop(Index)

  IO.puts(
    "#{n} partition(s): both dispatch orders, duplicates, reclaim, replacement and partition restart"
  )
end

for n <- [1, 2, 4] do
  Task.await(Task.async(fn -> run.(n) end), 15_000)
end
