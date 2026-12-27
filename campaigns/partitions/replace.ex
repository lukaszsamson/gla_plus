defmodule Campaign.Replace do
  alias PartitionSupervisor, as: Pool

  def run do
    :missing = lookup()
    {:ok, old} = start(2)
    child = lookup()
    true = Process.alive?(child)
    2 = Pool.partitions(:pool)
    :ok = Pool.stop(:pool)
    false = Process.alive?(child)
    :missing = lookup()

    {:ok, new} = start(1)
    true = old != new
    1 = Pool.partitions(:pool)
    replacement = lookup()
    true = Process.alive?(replacement)
    [{0, ^replacement, _, _}] = Supervisor.which_children(new)
    :replaced
  end

  def start_child(id) do
    {:ok, pid} = Campaign.Child.start_link(id)
    {:ok, pid, id}
  end

  defp start(size) do
    Pool.start_link(
      name: :pool,
      child_spec: %{id: Campaign.Child, start: {__MODULE__, :start_child, []}},
      with_arguments: fn [], id -> [id] end,
      partitions: size
    )
  end

  defp lookup do
    Pool.whereis_name({:pool, 1})
  catch
    :exit, {:noproc, {PartitionSupervisor, :partitions, [:pool]}} -> :missing
  end

  def fresh(view), do: view.result.c1 == {:ok, :replaced}
end
