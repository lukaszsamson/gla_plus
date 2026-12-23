defmodule Fix.NodeStepsCuts do
  @moduledoc """
  A process cuts the link between two nodes with messages of its own on
  their way (test/node_steps_rows_test.exs).
  """
  def take(time) do
    receive do
      {:m, k} -> k
    after
      time -> :none
    end
  end

  def takes(_), do: take(10)

  # the message is lost or not
  def sends_cuts(bob) do
    send(bob, {:m, 1})
    Node.disconnect(node(bob))
  end

  # a reply in flight when the replier cuts, and one behind the cut
  def asks(bob) do
    send(bob, {:ask, self()})

    receive do
      :pong -> :got
    after
      10 -> :lost
    end
  end

  def answers_cuts(alice) do
    receive do
      {:ask, from} ->
        send(from, :pong)
        Node.disconnect(node(alice))
        send(from, :pong)
        :answered
    after
      10 -> :none
    end
  end

  # three messages and two cuts: each send behind a cut makes the link again
  def naps_takes(_) do
    Process.sleep(0)
    [take(0), take(10), take(10)]
  end

  def sends_cuts_sends(alice) do
    send(alice, {:m, 1})
    Node.disconnect(node(alice))
    send(alice, {:m, 2})
    Node.disconnect(node(alice))
    send(alice, {:m, 3})
    :done
  end

  # carol goes round for ever on the node of the process that cuts, from
  # its end on; its message can still arrive, and alice crashes on it
  def crashes(_) do
    receive do
      {:m, 1} -> exit(:boom)
    after
      10 -> :none
    end
  end

  def loops_behind(bob) do
    ref = Process.monitor(bob)

    receive do
      {:DOWN, ^ref, _, _, _} -> naps()
    end
  end

  defp naps do
    Process.sleep(0)
    naps()
  end
end
