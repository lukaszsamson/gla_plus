# Signals that are looked up when they arrive, with the steps of a node
# taken together (test/step123_named_together_test.exs).
#
# Two nodes, alice on the left and bob on the right; each is given the
# other. What the processes do between two signals is what
# `node_steps: :together` makes one step of, or takes before all others:
# uses of a public table, persistent terms, a new reference,
# `Process.whereis/1`, a sleep.
defmodule Fix.NamedTogether do
  # the hellos that are in the mailbox, in their order
  defp hellos do
    first =
      receive do
        {:hello, n} -> [n]
      after
        0 -> []
      end

    second =
      receive do
        {:hello, n} -> [n]
      after
        0 -> []
      end

    first ++ second
  end

  # ---- alice: a message to the name, a monitor of it, a second message,
  # with uses of a table of her own between them. Then she waits for the
  # DOWN message (nobody had the name) or for bob's :fin.
  def sends_watching(bob) do
    :ets.new(:out, [:named_table, :public])
    name = {:box, node(bob)}
    send(name, {:hello, 1})
    :ets.insert(:out, {:sent, 1})
    ref = Process.monitor(name)
    :ets.insert(:out, {:sent, 2})
    send(name, {:hello, 2})
    :ets.insert(:out, {:sent, 3})
    send(bob, {:done, self()})

    receive do
      {:DOWN, ^ref, :process, _name, why} ->
        why

      :fin ->
        Process.demonitor(ref, [:flush])
        :watching
    end
  end

  # ---- bob: takes the name, gives it up and takes it again, with uses of
  # a table, a persistent term, a new reference and a look at the name in
  # between. Which hellos he has says when each arrived.
  def juggles(_alice) do
    :ets.new(:jug, [:named_table, :public])
    :ets.insert(:jug, {:n, 0})
    before = Process.whereis(:box)
    true = Process.register(self(), :box)
    :ets.insert(:jug, {:n, 1})
    :persistent_term.put({:jug, :k}, 1)
    _ = make_ref()
    mine = Process.whereis(:box) == self()
    true = Process.unregister(:box)
    :ets.insert(:jug, {:n, 2})
    [{:n, n}] = :ets.lookup(:jug, :n)
    true = Process.register(self(), :box)
    :ets.insert(:jug, {:n, 3})
    alice = receive(do: ({:done, alice} -> alice))
    got = hellos()
    send(alice, :fin)
    {before, mine, n, got}
  end

  # ---- bob beside a process of his node that takes the name and sleeps:
  # while it sleeps bob is alone on the node, and his uses of a table are
  # one step. The hellos arrive for the sleeper.
  def works_beside(_alice) do
    me = self()

    spawn(fn ->
      true = Process.register(self(), :box)
      Process.sleep(10)
      send(me, {:got, hellos()})
    end)

    :ets.new(:jug, [:named_table, :public])
    :ets.insert(:jug, {:n, 0})
    :ets.insert(:jug, {:n, 1})
    [{:n, n}] = :ets.lookup(:jug, :n)
    :persistent_term.put({:jug, :k}, n)
    :ets.insert(:jug, {:n, 2})
    receive do: ({:got, got} -> got)
  end

  def sends_two(bob) do
    name = {:box, node(bob)}
    send(name, {:hello, 1})
    send(name, {:hello, 2})
    :sent
  end

  # ---- a monitor of a pid whose process is gone, and the link goes
  # (step 120), while the other node uses a table.
  def watches_dead_cut(bob) do
    :ets.new(:out, [:named_table, :public])
    pid = receive(do: ({:dead, pid} -> pid))
    :ets.insert(:out, {:dead, pid})
    ref = Process.monitor(pid)
    :ets.insert(:out, {:ref, ref})
    true = Node.disconnect(node(bob))
    receive do: ({:DOWN, ^ref, :process, _pid, why} -> why)
  end

  def sends_dead_working(alice) do
    {pid, ref} = spawn_monitor(fn -> :ok end)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    :ets.new(:jug, [:named_table, :public])
    send(alice, {:dead, pid})
    :ets.insert(:jug, {:n, 1})
    :persistent_term.put({:jug, :k}, 1)
    :ets.insert(:jug, {:n, 2})
    _ = make_ref()
    :ets.lookup(:jug, :n)
  end
end
