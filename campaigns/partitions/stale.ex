defmodule Campaign.StaleRoute do
  # A request by key to a pool whose child for that key changes meanwhile.
  # The operation is the lookup and the call: what GenServer.call/3 does with
  # {:via, PartitionSupervisor, {name, key}}, written out, because the model
  # resolves only the :via names of Registry, and stops at another.
  use GenServer
  alias GlaPlus.Operation
  alias PartitionSupervisor, as: Pool

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)
  def init(arg), do: {:ok, arg}
  # (one process resizes the pool)
  def lock(_registry, _key, fun), do: fun.()
  def ready, do: :ok
  def two, do: 2

  def handle_call(:who, _from, state), do: {:reply, self(), state}

  def run(how) do
    name = :pool
    {:ok, supervisor} = Pool.start_link(name: name, child_spec: {__MODULE__, :ok}, partitions: 2)
    first = Pool.whereis_name({name, 1})
    parent = self()

    spawn(fn ->
      change(how, name, first)
      send(parent, :changed)
    end)

    answers = for _ <- 1..2, do: ask(name)
    receive do: (:changed -> :ok)
    # (it has done what it does about a child that ended)
    _ = Pool.count_children(name)
    last = ask(name)
    :ok = Supervisor.stop(supervisor)
    for answer <- answers ++ [last], do: named(answer, first)
  end

  # What happens to the child for key 1.
  defp change(:kill, _name, first) do
    ref = Process.monitor(first)
    Process.exit(first, :kill)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
  end

  defp change(:shrink, name, _first), do: Pool.resize!(name, 1)

  defp ask(name) do
    Operation.begin({:ask, 1})

    answer =
      try do
        GenServer.call(Pool.whereis_name({name, 1}), :who, :infinity)
      catch
        :exit, {reason, _} when reason in [:noproc, :killed, :shutdown] -> :gone
      end

    Operation.finish()
    answer
  end

  defp named(first, first), do: :first
  defp named(pid, _first) when is_pid(pid), do: :next
  defp named(other, _first), do: other

  # Who has key 1, from the table of the pool: {partition, pid} for each
  # child that was started, and how many partitions there are now.
  def owners(view) do
    for {_table, rows} <- :maps.to_list(view.tables),
        {:partitions, n, _max} when n > 0 <- rows,
        {partition, pid} when partition == rem(1, n) <- rows,
        do: {1, pid}
  end
end
