defmodule Fix.GlobalRaces do
  # Programs for test/step155_global_races_test.exs: what :global does
  # between the end of a connection, the nodedown its name server handles,
  # the nodeup of the next connection and the exchange of names. They run
  # in the model and on real nodes (GlaPlus.TwoNodes, GlaPlus.ThreeNodes
  # with connect_all: true).

  def idle(_, _), do: :ok

  defp holder, do: spawn(fn -> receive do: (:never -> :ok) end)

  # ---- a name on each side of a cut, the second registered when the
  # link is there again (the message makes it). The second node registers
  # another process, so that the resolver's kill does not end the one
  # whose result is read.
  def first(b, _c), do: first2(b)
  def second(a, _c), do: second2(a)

  # (a property that the run with both names breaks)
  def not_both(view) do
    view.result.alice != {:ok, :yes} or view.result.bob != {:ok, :yes}
  end

  def first2(b) do
    true = Node.disconnect(node(b))
    r = :global.register_name(:n, self())
    send(b, :go)
    r
  end

  def second2(_a) do
    receive do: (:go -> :ok)
    :global.register_name(:n, holder())
  end

  # ---- the same with the second node's own process under the name, a
  # sync and a message back: the first waits for it, or for the news that
  # the second process is dead (a process of the second node watches it).
  def waits(b, _c), do: waits2(b)
  def answers(a, _c), do: answers2(a)

  def waits2(b) do
    true = Node.disconnect(node(b))
    r = :global.register_name(:n, self())
    send(b, :go)

    receive do
      :done -> {r, :done}
      {:down, reason} -> {r, reason}
    end
  end

  def answers2(a) do
    receive do: (:go -> :ok)
    me = self()

    spawn(fn ->
      ref = Process.monitor(me)
      receive do: ({:DOWN, ^ref, _, _, reason} -> send(a, {:down, reason}))
    end)

    r = :global.register_name(:n, self())
    :ok = :global.sync()
    send(a, :done)
    r
  end

  # ---- a message to the node that will ask for the disconnect, sent
  # before the name server of the sender's node can have reported the
  # lost connection: it is in the connection before the report.
  def tells_third(b, c) do
    true = Node.disconnect(node(b))
    send(c, :go)
    :sent
  end

  def told(_a, _b) do
    receive do: (:go -> :got)
  end

  # ---- for real nodes only: name servers that are slow at the wrong
  # moment (suspended here). The third node's handles the two reports of
  # the lost connection when the two nodes are connected again and each
  # lists the other as pending; the second node's handles what it got
  # after the first node has acted. Each of the two then removes the
  # other and ignores the other's request to disconnect: the connection
  # stays, no names are exchanged over it, and sync/0 does not return.
  def held_rejoin(b, c) do
    receive do: (:held -> :ok)
    true = Node.disconnect(node(b))
    true = Node.connect(node(b))
    Process.sleep(300)
    send(b, :hold)
    receive do: (:held -> :ok)
    send(c, :release)
    Process.sleep(300)
    send(b, :release)
    Process.sleep(500)
    me = self()
    spawn(fn -> send(me, {:synced, :global.sync()}) end)

    synced =
      receive do
        {:synced, r} -> r
      after
        1_500 -> :sync_waits
      end

    {synced, Enum.sort(Node.list())}
  end

  def holds_later(a, _c) do
    receive do: (:hold -> :ok)
    holds_reports(a, nil)
  end

  def holds_reports(a, _b) do
    :ok = :sys.suspend(:global_name_server)
    send(a, :held)
    receive do: (:release -> :ok)
    :sys.resume(:global_name_server)
  end

  # ---- controls
  def stopper(b, _c), do: GlaPlus.Node.stop(node(b))
  def known(_b, _c), do: Node.list(:known)

  def reasons(_b, _c) do
    :net_kernel.monitor_nodes(true, nodedown_reason: true)
  end

  def hidden(_b, _c) do
    :net_kernel.monitor_nodes(true, node_type: :hidden)
  end

  def res(_name, p1, _p2), do: p1

  # a name on each side with a resolver of the program's, and a second
  # disconnect that can come while that resolver runs
  def left(b) do
    receive do: (:watching -> :ok)
    true = Node.disconnect(node(b))
    :yes = :global.register_name(:n, self(), &__MODULE__.res/3)
    receive do: (:registered -> :ok)
    Node.disconnect(node(b))
  end

  def right(a) do
    :ok = :net_kernel.monitor_nodes(true)
    send(a, :watching)
    receive do: ({:nodedown, _} -> :ok)
    r = :global.register_name(:n, holder(), &__MODULE__.res/3)
    send(a, :registered)
    r
  end
end
