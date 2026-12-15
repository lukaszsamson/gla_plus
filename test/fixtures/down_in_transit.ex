# The DOWN of a death that is on its way when the link goes
# (test/step122_down_in_transit_test.exs).
#
# The same functions run in the model and on two real nodes: alice on
# the left, bob on the right; each is given the other. bob has a worker;
# alice monitors it (or links to it) while it lives, and bob is told.
# Then the worker ends, bob waits for his own DOWN of it, and takes the
# link away (or not).
defmodule Fix.DownInTransit.Server do
  use GenServer

  def init(junk), do: {:ok, junk}

  # the server ends without a reply, with the large message to the caller
  # on the connection ahead of what its end sends
  def handle_call(:leave, {caller, _tag}, junk) do
    :erlang.send(caller, {:junk, junk}, [:nosuspend])
    {:stop, :normal, junk}
  end
end

defmodule Fix.DownInTransit do
  # What bob puts on the connection ahead of the DOWN on real nodes, so
  # that the DOWN is still in his node's queue when the link goes. The
  # model's nodes are named left and right, and there the size of a
  # message makes no difference: one byte.
  defp backlog, do: if(node() in [:left, :right], do: 1, else: 64_000_000)

  # The worker passes :watching on to bob. alice sends it to the worker
  # behind her monitor request or her link, so bob knows that the worker
  # is watched.
  defp worker do
    bob = self()

    spawn_monitor(fn ->
      receive do: (:watching -> send(bob, :watching))
      receive do: (:stop -> :ok)
    end)
  end

  defp down(ref) do
    receive do
      {:DOWN, ^ref, :process, _what, why} -> why
    end
  end

  # ---- alice

  # a monitor of the living worker, and the worker is told
  def watches(_bob) do
    pid = receive(do: ({:live, pid} -> pid))
    ref = Process.monitor(pid)
    send(pid, :watching)
    down(ref)
  end

  # the same, and bob is told when the DOWN is here
  def watches_tells(bob) do
    pid = receive(do: ({:live, pid} -> pid))
    ref = Process.monitor(pid)
    send(pid, :watching)
    why = down(ref)
    send(bob, :got)
    why
  end

  # a link instead of a monitor
  def links(_bob) do
    Process.flag(:trap_exit, true)
    pid = receive(do: ({:live, pid} -> pid))
    true = Process.link(pid)
    send(pid, :watching)
    receive do: ({:EXIT, ^pid, why} -> why)
  end

  # GenServer.call to a server that ends without a reply: the reason of
  # its end, or nodedown
  def asks(_bob) do
    pid = receive(do: ({:live, pid} -> pid))

    try do
      GenServer.call(pid, :leave, :infinity)
    catch
      :exit, {{:nodedown, _}, {GenServer, :call, _}} -> :nodedown
      :exit, {reason, {GenServer, :call, _}} -> reason
    end
  end

  # ---- bob

  # no link goes
  def ends(alice) do
    {w, r} = worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    :stays
  end

  # the worker ends, bob has its DOWN, the link goes
  def ends_cuts(alice) do
    {w, r} = worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    true = Node.disconnect(node(alice))
    :cut
  end

  # the same with a large message to alice on the connection first, sent
  # without waiting for room ([:nosuspend]: bob goes on while his node
  # still writes it out, and the worker's DOWN is behind it)
  def backlog_cuts(alice) do
    junk = :binary.copy(<<0>>, backlog())
    {w, r} = worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    :erlang.send(alice, {:junk, junk}, [:nosuspend])
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    true = Node.disconnect(node(alice))
    :cut
  end

  # the link goes when alice has the DOWN
  def ends_cuts_late(alice) do
    {w, r} = worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    receive do: (:got -> :ok)
    true = Node.disconnect(node(alice))
    :cut
  end

  # a server that ends when it is called; bob has its DOWN, the link goes
  def serves_cuts(alice) do
    {:ok, pid} = GenServer.start(Fix.DownInTransit.Server, :binary.copy(<<0>>, backlog()))
    r = Process.monitor(pid)
    send(alice, {:live, pid})
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    true = Node.disconnect(node(alice))
    :cut
  end
end
