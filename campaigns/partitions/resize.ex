defmodule Campaign.Resize do
  alias PartitionSupervisor, as: Pool

  def run(mode), do: run(mode, fn _ -> :ok end)

  def run(mode, step) do
    # Include the two names computed by Registry in the model's atom set.
    PartitionSupervisor.Registry.KeyPartition0 =
      Registry.Partition.key_name(PartitionSupervisor.Registry, 0)

    PartitionSupervisor.Registry.PIDPartition0 =
      Registry.Partition.pid_name(PartitionSupervisor.Registry, 0)

    {:ok, _} = Registry.start_link(keys: :unique, name: PartitionSupervisor.Registry)
    {:ok, sup} = Pool.start_link(name: :pool, child_spec: {Campaign.Child, :ok}, partitions: 2)
    first = lookup(0)
    old = lookup(1)
    true = first != old
    owner = self()

    case mode do
      :grow ->
        2 = Pool.resize!(:pool, 1)
        ^first = lookup(1)
        false = Process.alive?(old)

        spawn(fn -> resize(owner, :grown, 2, step) end)
        step.(:lookup)
        during = lookup(1)
        step.(:looked_up)

        receive do
          {:grown, 1} -> :ok
        end

        current = verify(sup, first, old, 2)

        cond do
          during == first -> :before
          during == current -> :after
          true -> :stale
        end

      :drain ->
        2 = Pool.resize!(:pool, 0)
        0 = Pool.partitions(:pool)
        false = Process.alive?(first)
        false = Process.alive?(old)
        :empty = route()

        # The failed resize must release the registry lock for the next caller.
        :rejected = invalid_resize()
        0 = Pool.partitions(:pool)
        spawn(fn -> resize(owner, :grown, 2, step) end)
        step.(:lookup)
        during = route()
        step.(:looked_up)

        receive do
          {:grown, 0} -> :ok
        end

        replacement = lookup(0)
        true = replacement != first
        current = verify(sup, replacement, old, 2)

        case during do
          :empty -> :empty
          ^current -> :restored
          _ -> :stale
        end

      :compete ->
        spawn(fn -> resize(owner, :shrunk, 1, step) end)
        spawn(fn -> resize(owner, :grown, 2, step) end)

        receive do
          {:shrunk, 2} -> :ok
        end

        previous =
          receive do
            {:grown, n} -> n
          end

        size = Pool.partitions(:pool)
        verify(sup, first, old, size)
        {previous, size}
    end
  end

  defp resize(owner, tag, size, step) do
    step.(size)
    previous = Pool.resize!(:pool, size)
    step.(tag)
    send(owner, {tag, previous})
  end

  defp lookup(key), do: Pool.whereis_name({:pool, key})

  defp route do
    lookup(1)
  rescue
    ArgumentError -> :empty
  end

  defp invalid_resize do
    Pool.resize!(:pool, 3)
  rescue
    ArgumentError -> :rejected
  end

  defp verify(sup, first, old, size) do
    ^size = Pool.partitions(:pool)
    ^first = lookup(0)
    true = Process.alive?(first)
    false = Process.alive?(old)
    current = lookup(1)
    true = Process.alive?(current)
    children = Supervisor.which_children(sup)
    true = Enum.any?(children, fn {id, pid, _, _} -> id == 0 and pid == first end)
    one = Enum.find(children, fn {id, _, _, _} -> id == 1 end)

    case size do
      1 ->
        {1, :undefined, _, _} = one
        ^first = current

      2 ->
        {1, ^current, _, _} = one
        true = current != first and current != old
    end

    current
  end

  def fresh(view), do: view.result.c1 in [{:ok, :before}, {:ok, :after}]
  def recovered(view), do: view.result.c1 in [{:ok, :empty}, {:ok, :restored}]
  def serial(view), do: view.result.c1 in [{:ok, {1, 2}}, {:ok, {2, 1}}]
  def seen(view, result), do: view.result.c1 == {:ok, result}
end
