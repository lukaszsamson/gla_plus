defmodule Campaign.Child do
  use GenServer
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)
  def init(arg), do: {:ok, arg}
end

defmodule Campaign.Routing do
  def two, do: 2
  def lock(_registry, _key, fun), do: fun.()
  def ready, do: :ok

  def run do
    {:ok, _} =
      PartitionSupervisor.start_link(
        name: :pool,
        child_spec: {Campaign.Child, :ok},
        partitions: 2
      )

    first = PartitionSupervisor.whereis_name({:pool, 0})
    second = PartitionSupervisor.whereis_name({:pool, 1})
    owner = self()

    spawn(fn ->
      2 = PartitionSupervisor.resize!(:pool, 1)
      send(owner, :resized)
    end)

    during = PartitionSupervisor.whereis_name({:pool, 1})

    receive do
      :resized -> :ok
    end

    after_resize = PartitionSupervisor.whereis_name({:pool, 1})
    {during in [first, second], after_resize == first, Process.alive?(after_resize)}
  end

  def correct(view), do: view.result.c1 == {:ok, {true, true, true}}
end
