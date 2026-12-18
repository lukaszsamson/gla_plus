# Controls of step 131 (test/step131_kernel_review_test.exs): two findings
# of a review of the kernel.
defmodule Fix.KernelReview131 do
  # ---- a row of steps that go first and make nothing (node_steps:
  # :together). Alice watches Bob, who ends, and then tells Carol :ok, or
  # tells her :boom and goes on for ever with something nobody else can
  # tell (`how`). Carol crashes on :boom. Every function is given the pids
  # of the other two processes, in the order alice, bob, carol.
  def watches(b, c, how) do
    ref = Process.monitor(b)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    case GlaPlus.Model.choose([:good, :bad]) do
      :good ->
        send(c, :ok)

      :bad ->
        send(c, :boom)
        goes_on(how, b)
    end
  end

  # a message to a process of another node that is gone: none is made
  defp goes_on(:pesters, b) do
    send(b, :noise)
    goes_on(:pesters, b)
  end

  # ... to a name of that node that nobody has: one is made each time,
  # until there are more than the bound allows
  defp goes_on(:calls_out, b) do
    send({:nobody, node(b)}, :noise)
    goes_on(:calls_out, b)
  end

  # a sleep of no time: it ends in the moment it began
  defp goes_on(:naps, b) do
    Process.sleep(0)
    goes_on(:naps, b)
  end

  defp goes_on(:polls, b) do
    receive do
    after
      0 -> :ok
    end

    goes_on(:polls, b)
  end

  def ends(_a, _c), do: :done

  def waits(_a, _b) do
    receive do
      :ok -> :ok
      :boom -> exit(:boom)
    end
  end
end
