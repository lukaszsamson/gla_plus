# What another node is told of a death is on its way like a message
# (test/step124_down_on_its_way_test.exs).
#
# The same functions run in the model and on two real nodes: alice on
# the left, bob on the right; each is given the other. bob has a worker;
# alice monitors it (or links to it) while it lives, and bob is told.
# Then the worker ends and bob has his own DOWN of it.
defmodule Fix.DownOnItsWay do
  # (the model's nodes have these names, real nodes do not)
  defp model?, do: node() in [:left, :right, :a, :b, :c]

  # What bob puts on the connection ahead of the news on real nodes.
  defp backlog, do: if(model?(), do: 1, else: 64_000_000)

  # A worker that ends when it is told to; it passes :watching on to bob.
  defp worker do
    bob = self()

    spawn_monitor(fn ->
      receive do: (:watching -> send(bob, :watching))
      receive do: (:stop -> :ok)
    end)
  end

  # A process that ends with a reason that is no atom tells the watchers
  # of its own node first, then the other nodes (erl_process.c, the
  # phases of erts_continue_exit_process). On real nodes a third process
  # makes 300000 monitors of this worker, so that the first part takes
  # some milliseconds, and bob, who made the first monitor, goes on at
  # once.
  defp slow_worker do
    bob = self()

    {w, r} =
      spawn_monitor(fn ->
        receive do: (:watching -> send(bob, :watching))
        receive do: (:stop -> exit({:shutdown, :bye}))
      end)

    if not model?() do
      spawn(fn ->
        for _ <- 1..300_000, do: Process.monitor(w)
        send(bob, :crowd)
        Process.sleep(:infinity)
      end)

      receive do: (:crowd -> :ok)
    end

    {w, r}
  end

  defp down(ref) do
    receive do
      {:DOWN, ^ref, :process, _what, why} -> why
    end
  end

  defp watched do
    pid = receive(do: ({:live, pid} -> pid))
    ref = Process.monitor(pid)
    send(pid, :watching)
    {pid, ref}
  end

  defp linked do
    Process.flag(:trap_exit, true)
    pid = receive(do: ({:live, pid} -> pid))
    true = Process.link(pid)
    send(pid, :watching)
    pid
  end

  defp asks(bob) do
    send(bob, :ping)
    receive do: (:pong -> :ok)
  end

  # ---- alice

  # what is first in the mailbox: the DOWN, or what bob says of the death
  def told(_bob) do
    {_pid, ref} = watched()

    receive do
      {:DOWN, ^ref, :process, _, why} -> {:down, why}
      :over -> {:over, down(ref)}
    end
  end

  # the same with a link
  def told_link(_bob) do
    pid = linked()

    receive do
      {:EXIT, ^pid, why} -> {:exit, why}
      :over -> {:over, receive(do: ({:EXIT, ^pid, why} -> why))}
    end
  end

  # the reasons of two workers
  def watches_two(_bob) do
    {_, r1} = watched()
    {_, r2} = watched()
    {down(r1), down(r2)}
  end

  # the worker's last message, and the reason
  def last_word(_bob) do
    {_pid, ref} = watched()
    why = down(ref)
    {receive(do: ({:last, _} -> :last), after: (0 -> :none)), why}
  end

  # the monitor is taken away when bob has said that the worker is gone:
  # no DOWN after that
  def unwatches(bob) do
    {_pid, ref} = watched()
    receive do: (:over -> :ok)
    true = Process.demonitor(ref, [:flush])
    asks(bob)
    receive do: ({:DOWN, ^ref, _, _, _} -> :down), after: (0 -> :none)
  end

  # the link is taken away then: an EXIT message only if it was there
  def unlinks(bob) do
    pid = linked()
    receive do: (:over -> :ok)
    true = Process.unlink(pid)
    there = receive(do: ({:EXIT, ^pid, why} -> why), after: (0 -> :none))
    asks(bob)
    {there, receive(do: ({:EXIT, ^pid, why} -> why), after: (0 -> :none))}
  end

  # a second link while the exit signal of the first is on its way is the
  # same link; the first EXIT message has the reason of the death
  def links_again(_bob) do
    pid = linked()
    receive do: (:over -> :ok)
    true = Process.link(pid)
    receive do: ({:EXIT, ^pid, why} -> why)
  end

  # A process linked to the worker that does not trap exits: the worker's
  # end with :normal does nothing to it, a link that goes ends it.
  def helper_links(_bob) do
    pid = receive(do: ({:live, pid} -> pid))

    {_h, r} =
      spawn_monitor(fn ->
        true = Process.link(pid)
        send(pid, :watching)
        receive do: (:never -> :ok)
      end)

    receive do
      {:DOWN, ^r, _, _, why} -> why
      :over -> :lives
    end
  end

  # alice stops the node of the worker when bob has said it is gone
  def stops(bob) do
    right = node(bob)
    {_pid, ref} = watched()
    receive do: (:over -> :ok)
    :ok = GlaPlus.Node.stop(right)
    down(ref)
  end

  # ---- bob

  # no link goes; alice is told of the death by bob
  def tells(alice) do
    {w, r} = slow_worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    send(alice, :over)
    :told
  end

  def tells_pongs(alice) do
    :told = tells(alice)
    receive do: (:ping -> send(alice, :pong))
    :told
  end

  # the worker ends, bob has its DOWN, the link goes (no large message:
  # the worker has not told alice's node yet)
  def cuts(alice) do
    {w, r} = slow_worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    true = Node.disconnect(node(alice))
    :cut
  end

  # the same for a worker that ends with :normal, with the large message
  # ahead; bob then says so (over a new link)
  def cuts_tells(alice) do
    junk = :binary.copy(<<0>>, backlog())
    {w, r} = worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    :erlang.send(alice, {:junk, junk}, [:nosuspend])
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    true = Node.disconnect(node(alice))
    send(alice, :over)
    :cut
  end

  # no link goes, and the reason is :normal
  def normal_tells(alice) do
    {w, r} = worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    send(alice, :over)
    :told
  end

  # two workers end, one after the other, then the link goes; the large
  # message is ahead of both
  def two_end(alice) do
    junk = :binary.copy(<<0>>, backlog())
    {w1, r1} = worker()
    send(alice, {:live, w1})
    receive do: (:watching -> :ok)
    {w2, r2} = worker()
    send(alice, {:live, w2})
    receive do: (:watching -> :ok)
    :erlang.send(alice, {:junk, junk}, [:nosuspend])
    send(w1, :stop)
    receive do: ({:DOWN, ^r1, _, _, _} -> :ok)
    send(w2, :stop)
    receive do: ({:DOWN, ^r2, _, _, _} -> :ok)
    true = Node.disconnect(node(alice))
    :cut
  end

  # the worker's last act is a message to alice, large on real nodes
  # (sent without waiting for room: the worker goes on and ends)
  def last_cuts(alice) do
    bob = self()
    junk = :binary.copy(<<0>>, backlog())

    {w, r} =
      spawn_monitor(fn ->
        receive do: (:watching -> send(bob, :watching))
        receive do: (:stop -> :ok)
        :erlang.send(alice, {:last, junk}, [:nosuspend])
      end)

    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    true = Node.disconnect(node(alice))
    :cut
  end

  # ---- uses of a table of the own node, a persistent term and a new
  # reference while the DOWN is on its way: what node_steps: :together
  # makes one step of, or takes first

  def works(_bob) do
    :ets.new(:out, [:named_table, :public])
    {_pid, ref} = watched()
    :ets.insert(:out, {:n, 1})
    :persistent_term.put({:out, :k}, 1)
    _ = make_ref()
    :ets.insert(:out, {:n, 2})
    early = receive(do: ({:DOWN, ^ref, _, _, why} -> why), after: (0 -> :none))
    :ets.insert(:out, {:n, 3})
    [{:n, n}] = :ets.lookup(:out, :n)
    {n, early, if(early == :none, do: down(ref), else: early)}
  end

  def works_cuts(alice) do
    :ets.new(:jug, [:named_table, :public])
    {w, r} = worker()
    send(alice, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    :ets.insert(:jug, {:n, 1})
    :persistent_term.put({:jug, :k}, 1)
    :ets.insert(:jug, {:n, 2})
    true = Node.disconnect(node(alice))
    :cut
  end

  # ---- three nodes: the worker is c's, c tells b, b tells a

  def a_told(_b, _c), do: told(nil)

  def b_passes(a, _c) do
    receive do: (:over -> :ok)
    send(a, :over)
    :passed
  end

  def c_tells(a, b) do
    {w, r} = slow_worker()
    send(a, {:live, w})
    receive do: (:watching -> :ok)
    send(w, :stop)
    receive do: ({:DOWN, ^r, _, _, _} -> :ok)
    send(b, :over)
    :told
  end
end
