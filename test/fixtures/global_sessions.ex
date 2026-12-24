defmodule Fix.GlobalSessions do
  @moduledoc """
  Sessions of the name servers of `:global` that end on one side only:
  a locker that waits for ever
  (test/step184_global_stuck_and_erased_test.exs).
  """

  def idle(_, _), do: :ok

  # Nothing of a cut is on its way after this (clock: :quiet).
  defp rest do
    ref = :erlang.start_timer(2000, self(), :rest)
    receive do: ({:timeout, ^ref, :rest} -> :ok)
  end

  # ---- c leaves and joins again, and the connection to a is cut while
  # the name servers may be in the middle of that
  def cuts_the_join(_b, c) do
    true = Node.disconnect(node(c))
    rest()
    true = Node.connect(node(c))
    Node.disconnect(node(c))
    rest()
    :global.register_name(:n, self())
  end

  # ... without the second cut
  def lets_it_join(_b, c) do
    true = Node.disconnect(node(c))
    rest()
    true = Node.connect(node(c))
    rest()
    :global.register_name(:n, self())
  end

  # ---- no use of :global at all
  def only_cuts(_b, c), do: Node.disconnect(node(c))
end
