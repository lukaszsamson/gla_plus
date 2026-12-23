defmodule Fix.GlobalReplay do
  def own(bob) do
    :yes = :global.register_name(:leader, self())
    send(bob, :ready)
    receive do: (:done -> :ok)
    :ok = :global.unregister_name(:leader)
    :global.whereis_name(:leader)
  end

  def compete(alice) do
    receive do: (:ready -> :ok)
    :ok = :global.sync()
    claim = :global.register_name(:leader, self())
    owner = :global.whereis_name(:leader)
    names = :global.registered_names()
    send(alice, :done)
    {claim, owner == alice, names}
  end

  def original(bob) do
    :yes = :global.register_name(:worker, self())
    send(bob, :ready)
    receive do: (:replaced -> :global.send(:worker, :job) == bob)
  end

  def replace(alice) do
    receive do: (:ready -> :ok)
    :yes = :global.re_register_name(:worker, self())
    send(alice, :replaced)
    receive do: (:job -> :received)
  end

  def not_received(view), do: view.result.bob != {:ok, :received}
  def race, do: :global.register_name(:single, self())
  def never_wins(view), do: view.result.alice != {:ok, :yes}
  def idle, do: :ok

  def not_shared(view), do: view.result.bob != {:ok, {:no, true, [:leader]}}

  # ---- three nodes: a leaves b and registers, and c reads the name when
  # a has told it
  def tells(bob, carol) do
    true = Node.disconnect(node(bob))
    result = :global.register_name(:n, self())
    send(carol, :go)
    result
  end

  def reads(alice, _bob) do
    receive do: (:go -> :ok)
    :global.whereis_name(:n) == alice
  end

  def not_read(view), do: view.result.carol != {:ok, true}
end
