defmodule Fix.GlobalLate do
  # Programs for test/step183_global_late_apply_test.exs: a connection
  # ends while the name servers of :global exchange their names over it,
  # and one of them has the names of the other already.

  def idle, do: :ok

  # ---- two nodes: the name is given up while they are apart
  def gives_up(bob) do
    true = Node.disconnect(node(bob))
    :yes = :global.register_name(:n, self())
    true = Node.connect(node(bob))
    true = Node.disconnect(node(bob))
    :ok = :global.unregister_name(:n)
    true = Node.connect(node(bob))
    :ok = :global.sync()
    :global.whereis_name(:n)
  end

  # the same without the second cut: the names are exchanged to the end
  def gives_up_connected(bob) do
    true = Node.disconnect(node(bob))
    :yes = :global.register_name(:n, self())
    true = Node.connect(node(bob))
    :ok = :global.sync()
    :ok = :global.unregister_name(:n)
    :global.whereis_name(:n)
  end

  def stays_gone(view), do: view.result.alice in [:none, {:ok, :undefined}]

  # ---- three nodes: b takes the name that a has given up. (All three come
  # apart after the first cut; the timer fires when that is over.)
  def moves(bob, carol) do
    true = Node.disconnect(node(bob))
    ref = :erlang.start_timer(2000, self(), :rest)
    receive do: ({:timeout, ^ref, :rest} -> :ok)
    :yes = :global.register_name(:n, self())
    true = Node.connect(node(carol))
    true = Node.disconnect(node(carol))
    :ok = :global.unregister_name(:n)
    send(bob, :free)
    :ok
  end

  def takes(owner) do
    receive do: (:free -> :ok)
    :global.register_name(:n, owner)
  end

  def owner_lives(view), do: view.result.bob != {:ok, :yes} or view.alive.owner
end
