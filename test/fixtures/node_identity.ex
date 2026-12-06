# Integers that are unique on one node (test/step103_node_identity_test.exs).
#
# Two nodes, left and right: alice on the left is given bob's pid, bob on
# the right alice's. `:erlang.unique_integer/1` counts in one VM: another
# node gives the same integers, and so does a node that starts again.
defmodule Fix.NodeIdentity do
  @mono [:monotonic, :positive]

  defp ints(n, opts), do: for(_ <- 1..n, do: :erlang.unique_integer(opts))
  defp increasing?(l), do: l == Enum.sort(l) and l == Enum.uniq(l)

  # ---- two nodes count on their own: alice makes forty, then bob, told
  # by alice, makes three. Bob's are the later ones and not the greater.
  def counts(bob) do
    mine = ints(40, @mono)
    plain = ints(3, []) ++ ints(3, [:positive]) ++ ints(3, [:monotonic])
    send(bob, {:made, self()})
    theirs = receive do: ({:ints, l} -> l)

    {increasing?(mine), increasing?(theirs), hd(theirs) > List.last(mine),
     Enum.uniq(plain) == plain}
  end

  def counts_later(alice) do
    receive do: ({:made, ^alice} -> :ok)
    send(alice, {:ints, ints(3, @mono)})
    :told
  end

  # ---- a node that starts again counts from the start: what the new
  # process makes first is not greater than what the old one made last.
  # Its pid and its reference are not the old ones.
  def restarts(bob) do
    right = node(bob)
    {pid, ref, old} = receive do: ({:made, pid, ref, l} -> {pid, ref, l})
    :ok = GlaPlus.Node.stop(right)
    :ok = GlaPlus.Node.start(right)
    {pid2, ref2, new} = receive do: ({:made, pid, ref, l} -> {pid, ref, l})

    {pid == bob, pid2 == pid, ref2 == ref, node(pid2) == node(pid), increasing?(old),
     increasing?(new), hd(new) > List.last(old)}
  end

  def makes(alice) do
    send(alice, {:made, self(), make_ref(), ints(40, @mono)})
    receive do: (:never -> :ok)
  end

  def makes_again(alice) do
    send(alice, {:made, self(), make_ref(), ints(3, @mono)})
    :made
  end

  # ---- a process that keeps the generation of the other node's server
  # (an integer the server made when it started, as a library does to
  # tell a server that has started again from the one before) and takes a
  # hello for a stale one unless its integer is greater. The integer of a
  # node that has started again is not greater.
  def tracks(bob), do: tracker(bob, false)
  # ... and one that forgets the generation when the node goes
  def tracks_and_forgets(bob), do: tracker(bob, true)

  defp tracker(bob, forgets) do
    right = node(bob)
    :ok = :net_kernel.monitor_nodes(true)
    known = receive do: ({:hello, generation, ^bob} -> generation)
    :ok = GlaPlus.Node.stop(right)
    receive do: ({:nodedown, ^right} -> :ok)
    known = if forgets, do: nil, else: known
    :ok = GlaPlus.Node.start(right)

    receive do
      {:hello, generation, _pid} when known == nil or generation > known -> :peer
      {:hello, _generation, _pid} -> :stale
    end
  end

  # (a node that has been up for a while: it has made integers before)
  def old_server(alice) do
    generation = List.last(ints(20, @mono))
    send(alice, {:hello, generation, self()})
    receive do: (:never -> :ok)
  end

  def new_server(alice) do
    send(alice, {:hello, :erlang.unique_integer(@mono), self()})
    :said
  end

  def has_peer(view), do: view.result.alice == {:ok, :peer}
end

defmodule Fix.NodeIdentityOne do
  # one node: one counter, whoever calls
  def main do
    first = [:erlang.unique_integer(), :erlang.unique_integer([:positive])]
    me = self()
    spawn(fn -> send(me, {:int, :erlang.unique_integer([:monotonic])}) end)
    other = receive do: ({:int, i} -> i)
    {first, other, System.unique_integer([:positive, :monotonic])}
  end
end

defmodule Fix.NodeIdentityMany do
  # a node with three processes that stops: the line of the stop lists
  # them in the order of the pids
  def stops(bob) do
    receive do: (:ready -> :ok)
    :ok = GlaPlus.Node.stop(node(bob))
    :stopped
  end

  def three(alice) do
    spawn(fn -> receive(do: (:never -> :ok)) end)
    spawn(fn -> receive(do: (:never -> :ok)) end)
    send(alice, :ready)
    receive do: (:never -> :ok)
  end

  def never(_view), do: false
end
