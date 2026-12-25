defmodule Fix.GlobalResolverNode do
  # Programs for test/step188_global_resolver_node_test.exs: where the
  # default resolver of :global runs, and what a cut takes with it. In each
  # the two nodes come apart first (the timers fire when that is over).

  defp apart do
    ref = :erlang.start_timer(2000, self(), :apart)
    receive do: ({:timeout, ^ref, :apart} -> :ok)
  end

  def idle, do: :ok

  # ---- Each node gives the name :n to a process of the other one: a to
  # carol, c to bob. The resolver runs on the node of the process that the
  # smaller node (a) has the name for, and kills it there. a is told after
  # that.
  def gives_other(carol, bob) do
    true = Node.disconnect(node(carol))
    apart()
    yes = :global.register_name(:n, carol)

    if yes == :yes and :global.whereis_name(:n) == bob do
      # (only the resolver gives the name to bob then)
      ref = Process.monitor(carol)
      send(carol, {:ping, self()})

      receive do
        :pong -> :answered
        {:DOWN, ^ref, _, _, _} -> :gone
      end
    else
      send(carol, :done)
      :other
    end
  end

  def answers(bob) do
    apart()
    :global.register_name(:n, bob)

    receive do
      {:ping, p} -> send(p, :pong)
      :done -> :ok
    end
  end

  def no_answer(view), do: view.result.alice != {:ok, :answered}

  # ---- Each has the name itself, and c has one more, for dave. When a sees that
  # one the resolver has run. Then a cuts the connection and gives the
  # name up.
  def sees_and_cuts(carol) do
    true = Node.disconnect(node(carol))
    apart()
    :yes = :global.register_name(:n, self())
    true = Node.connect(node(carol))
    :ok = :global.sync()

    if :global.whereis_name(:m) != :undefined do
      true = Node.disconnect(node(carol))
      :ok = :global.unregister_name(:n)
      :seen
    else
      :other
    end
  end

  def names_two(dave) do
    apart()

    if :global.register_name(:n, self()) == :yes,
      do: :global.register_name(:m, dave),
      else: :no
  end

  def is_killed(view), do: view.result.alice != {:ok, :seen} or not view.alive.carol

  # ---- Each has the name itself, and a cuts the connection as soon as it
  # is there. Nothing but the name servers connects them again.
  def cuts_at_once(carol) do
    true = Node.disconnect(node(carol))
    apart()
    :yes = :global.register_name(:n, self())
    true = Node.connect(node(carol))
    true = Node.disconnect(node(carol))
    :ok
  end

  # (the same, connected and cut once more)
  def cuts_twice(carol) do
    :ok = cuts_at_once(carol)
    true = Node.connect(node(carol))
    true = Node.disconnect(node(carol))
    :ok
  end

  def takes_too do
    apart()
    :global.register_name(:n, self())
  end

  # ---- Three nodes that come apart. Then a and b are connected, c joins
  # a, and a loses b while it exchanges names with c.
  def loses_third(bob, carol) do
    true = Node.disconnect(node(bob))
    apart()
    true = Node.connect(node(bob))
    :ok = :global.sync()
    true = Node.connect(node(carol))
    Node.disconnect(node(bob))
  end
end
