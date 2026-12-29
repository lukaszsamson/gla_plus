Code.require_file("client.ex", __DIR__)

defmodule Campaign.PoolTrial do
  alias Campaign.{Borrower, PoolWorker}

  defp start do
    {:ok, pool} = NimblePool.start_link(worker: {PoolWorker, :state}, pool_size: 1)
    pool
  end

  def queue(command) do
    pool = start()
    if command == :wrap, do: :wrapped = Borrower.immediate(pool)
    first = Task.async(fn -> Borrower.wait_for_turn(pool) end)
    second = Task.async(fn -> Borrower.wait_for_turn(pool) end)
    :released = Borrower.hold(pool, first.pid, second.pid, command)

    expected =
      case command do
        :wrap -> :raw
        :accept -> :worker
        _ -> "rejected"
      end

    ^expected = Task.await(first)

    # The holder's checkin precedes its system call to the same pool.
    # Inspect the idle worker and request together, without a timed wait.
    if command == :skip do
      state = :sys.get_state(pool)
      [{:worker, _}] = :queue.to_list(state.resources)
      [{pid, ref}] = :queue.to_list(state.queue)
      true = pid == second.pid
      {^pid, _, :command, {:second, _}, :infinity} = Map.fetch!(state.requests, ref)
      true = Process.alive?(pid)

      # A later checkout can take the idle worker. Its return wakes the waiter.
      :worker = Borrower.use_worker(pool, :later)
    end

    :worker = Task.await(second)
    :ok = NimblePool.stop(pool)
  end

  def monitors(command) do
    pool = start()
    expected = if command == :accept, do: :worker, else: "rejected"
    for _ <- 1..3, do: ^expected = Borrower.use_worker(pool, command)
    {:monitors, monitors} = Process.info(self(), :monitors)
    count = Enum.count(monitors, &(&1 == {:process, pool}))
    :ok = NimblePool.stop(pool)

    for _ <- 1..count//1 do
      receive do
        {:DOWN, _, :process, ^pool, :normal} -> :ok
      after
        5000 -> raise "missing notification"
      end
    end

    count
  end
end

alias Campaign.PoolTrial
trials = String.to_integer(System.get_env("TRIALS", "10"))
true = trials > 0

for command <- [:accept, :reject, :skip, :wrap] do
  for _ <- 1..trials do
    :ok = Task.await(Task.async(fn -> PoolTrial.queue(command) end), 10_000)
  end

  IO.puts("#{command}: #{trials} queue trials")
end

# The released 1.2.0 leaks monitors. Upstream main fixes that part.
unless System.argv() == ["queue"] do
  for command <- [:accept, :reject, :skip] do
    expected = if command == :accept, do: 0, else: 3

    for _ <- 1..trials do
      ^expected = Task.await(Task.async(fn -> PoolTrial.monitors(command) end), 10_000)
    end

    IO.puts("#{command}: #{expected} caller monitors after 3 calls (#{trials} trials)")
  end
end
