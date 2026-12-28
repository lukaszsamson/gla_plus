defmodule Campaign.Replace do
  alias PartitionSupervisor, as: Pool

  def run, do: replace(:pool)

  def via do
    Pool.Registry.KeyPartition0 = Registry.Partition.key_name(Pool.Registry, 0)
    Pool.Registry.PIDPartition0 = Registry.Partition.pid_name(Pool.Registry, 0)
    {:ok, _} = Registry.start_link(keys: :unique, name: Pool.Registry)
    {:ok, _} = Registry.start_link(keys: :unique, name: Campaign.Index)
    replace({:via, Registry, {Campaign.Index, :pool}})
  end

  defp replace(name) do
    :missing = lookup(name)
    {:ok, old} = start(name, 2)
    {:error, {:already_started, ^old}} = start(name, 1)
    child = lookup(name)
    true = Process.alive?(child)
    2 = Pool.partitions(name)
    :ok = Pool.stop(name)
    false = Process.alive?(child)
    :missing = lookup(name)

    {:ok, new} = start(name, 1)
    true = old != new
    ^new = GenServer.whereis(name)
    1 = Pool.partitions(name)
    replacement = lookup(name)
    true = Process.alive?(replacement)
    [{0, ^replacement, _, _}] = Supervisor.which_children(new)
    :replaced
  end

  def start_child(id) do
    {:ok, pid} = Campaign.Child.start_link(id)
    {:ok, pid, id}
  end

  defp start(name, size) do
    Pool.start_link(
      name: name,
      child_spec: %{id: Campaign.Child, start: {__MODULE__, :start_child, []}},
      with_arguments: fn [], id -> [id] end,
      partitions: size
    )
  end

  defp lookup(name) do
    Pool.whereis_name({name, 1})
  catch
    :exit, {:noproc, {PartitionSupervisor, :partitions, [^name]}} -> :missing
  end

  def fresh(view), do: view.result.c1 == {:ok, :replaced}
end
