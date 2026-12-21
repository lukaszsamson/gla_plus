defmodule Fix.HordeRegistry do
  # Targets of computed calls in Horde and DeltaCrdt, and names built at run time.
  def callbacks,
    do: [
      {DeltaCrdt.AWLWWMap, :join_or_maps},
      {DeltaCrdt.AWLWWMap, :join_dot_sets},
      {Horde.RegistryImpl, :on_diffs},
      {DeltaCrdt.AWLWWMap, :add},
      {DeltaCrdt.AWLWWMap, :remove},
      {DeltaCrdt.CausalCrdt, :start_link},
      {DeltaCrdt, :start_link},
      {Horde.RegistryImpl, :start_link}
    ]

  def atoms, do: [:pids_pool, :keys_pool, :members_pool, :"pool.Crdt", :"pool.Supervisor"]

  # One replica, no peers or periodic sync. The Merkle index serves peer
  # comparison only. The AWLWWMap itself handles every local mutation.
  def identity(mm), do: mm
  def prepare(_, _), do: {:continue, nil}
  def diff(_, _, _), do: {:ok, []}
  def id(_), do: 1
  def time(_), do: 2
  def ignore(_, _, _), do: :ok
  def put(index, _, _), do: index
  def delete(index, _), do: index

  def run do
    {:ok, _} = Horde.Registry.start_link(keys: :unique, name: :pool)
    round_trip(:one)
  end

  def round_trip(key) do
    {:ok, _} = Horde.Registry.register(:pool, key, :first)

    visible =
      case Horde.Registry.lookup(:pool, key) do
        [] -> false
        [{owner, :first}] when owner == self() -> true
      end

    # The CRDT sent its diff before replying to the registry. Let the
    # registry consume that message before attempting a duplicate.
    _ = GenServer.call(:pool, :members)
    {:error, {:already_registered, pid}} = Horde.Registry.register(:pool, key, :second)
    [{^pid, value}] = Horde.Registry.lookup(:pool, key)
    {_, ^pid, ^value} = DeltaCrdt.get(:"pool.Crdt", {:key, key})
    :ok = Horde.Registry.unregister(:pool, key)

    {visible, pid == self(), value, Horde.Registry.lookup(:pool, key),
     DeltaCrdt.get(:"pool.Crdt", {:key, key})}
  end

  def result(view), do: view.result.alice
end
