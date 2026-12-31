defmodule Fix.GlobalSessions do
  @moduledoc """
  Sessions of the name servers of `:global` that end on one side only:
  a locker that waits for ever, and a name that a connected node loses
  (test/step184_global_stuck_and_erased_test.exs).
  """

  def idle(_, _), do: :ok
  def knows_name, do: is_pid(:global.whereis_name(:n))
  def answer(view), do: view.result.alice

  def register_and_cut do
    :yes = :global.register_name(:n, self())
    Node.disconnect(:b)
    length(Node.list())
  end

  def still_connected(view), do: view.links != []

  # Nothing of a cut is on its way after this (clock: :quiet).
  defp rest do
    ref = :erlang.start_timer(2000, self(), :rest)
    receive do: ({:timeout, ^ref, :rest} -> :ok)
  end

  # (b registers the name in between)
  defp leaves(b, c) do
    Node.disconnect(node(b))
    Node.disconnect(node(c))
    rest()
    rest()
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

  # ---- a joins b, which has the name, and c at once
  def joins_both(b, c) do
    leaves(b, c)
    Node.connect(node(b))
    Node.connect(node(c))
    looks()
  end

  # ... one after the other
  def joins_in_turn(b, c) do
    leaves(b, c)
    Node.connect(node(b))
    rest()
    Node.connect(node(c))
    looks()
  end

  defp looks() do
    rest()
    {length(Node.list()), is_pid(:global.whereis_name(:n))}
  end

  def owns(_, _) do
    rest()
    :global.register_name(:n, self())
  end

  @doc "A node that is connected to both others knows the name."
  def knows(view), do: view.result.alice != {:ok, {2, false}}
end
