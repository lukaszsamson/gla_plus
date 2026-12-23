defmodule Fix.NodeStepsRows do
  @moduledoc """
  Rows of steps that `node_steps: :together` takes before all others.

  `alice` waits for the end of `carol`, sends `bob` a message he crashes
  on and goes round for ever; the three are on three nodes, so nothing
  but the order of the steps keeps the message from arriving.
  """
  def done(_alice, _bob, _carol), do: :done

  def victim(_alice, _bob, _carol) do
    receive do
      {:m, 2} -> exit(:boom)
    after
      50 -> :none
    end
  end

  def uniques(_alice, bob, carol), do: start(bob, carol, &unique/0)
  def timers(_alice, bob, carol), do: start(bob, carol, &timer/0)
  def refs(_alice, bob, carol), do: start(bob, carol, &deep_refs/0)
  def sleeps(_alice, bob, carol), do: start(bob, carol, &deep_sleeps/0)

  def calls_out(_alice, bob, carol) do
    await_down(carol)
    send(bob, {:m, 2})
    call_out(node(bob))
  end

  defp start(bob, carol, loop) do
    await_down(carol)
    send(bob, {:m, 2})
    loop.()
  end

  defp await_down(pid) do
    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end
  end

  defp unique do
    System.unique_integer()
    unique()
  end

  defp timer do
    Process.send_after(self(), :tick, 1000)
    timer()
  end

  # (not a tail call: the stack grows)
  defp deep_refs, do: [make_ref() | deep_refs()]
  defp deep_sleeps, do: [Process.sleep(0) | deep_sleeps()]

  defp call_out(site) do
    send({:nobody, site}, :noise)
    call_out(site)
  end
end
