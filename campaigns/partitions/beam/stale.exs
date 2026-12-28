# A request by key to a PartitionSupervisor that begins after the child of the
# key has ended and before the supervisor has started the next one:
#
#   elixir campaigns/partitions/beam/stale.exs
#
# PartitionSupervisor.whereis_name/1 returns what the table has, and the
# supervisor puts the next child there when it has started it. The script
# holds the supervisor (:sys.suspend/1), then does the same without a hold.
defmodule Child do
  use GenServer
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)
  def init(arg), do: {:ok, arg}
  def handle_call(:who, _from, state), do: {:reply, self(), state}
end

via = {:via, PartitionSupervisor, {:pool, 1}}

kill = fn pid ->
  ref = Process.monitor(pid)
  Process.exit(pid, :kill)
  receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
end

ask = fn ->
  try do
    GenServer.call(via, :who)
  catch
    :exit, {:noproc, {GenServer, :call, _}} -> :noproc
  end
end

start = fn ->
  {:ok, supervisor} =
    PartitionSupervisor.start_link(
      name: :pool,
      child_spec: {Child, :ok},
      partitions: 2,
      max_restarts: 1_000_000
    )

  supervisor
end

supervisor = start.()
first = GenServer.whereis(via)
:ok = :sys.suspend(supervisor)
kill.(first)
found = GenServer.whereis(via)
during = ask.()
:ok = :sys.resume(supervisor)
_ = PartitionSupervisor.count_children(:pool)
next = ask.()

true = found == first and not Process.alive?(found) and during == :noproc
true = is_pid(next) and next != first
IO.puts("held: the lookup returns the dead child, the call exits with :noproc, later another answers")

runs = 2000

counts =
  Enum.frequencies(
    for _ <- 1..runs do
      before = GenServer.whereis(via)
      kill.(before)
      # Begins after the caller knows that the child is dead.
      found = GenServer.whereis(via)
      _ = PartitionSupervisor.count_children(:pool)
      if found == before, do: :dead_child, else: :next_child
    end
  )

IO.puts("not held: #{inspect(counts)} of #{runs} lookups")
