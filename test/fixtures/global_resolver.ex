defmodule Fix.GlobalResolver do
  def first(b) do
    true = Node.disconnect(node(b))
    r = :global.register_name(:n, self(), &__MODULE__.pick/3)
    send(b, :go)
    r
  end

  def second do
    receive do: (:go -> :ok)
    :global.register_name(:n, self(), &__MODULE__.pick/3)
  end

  def pick(:n, _remote, local), do: local

  def stale(b) do
    true = Node.disconnect(node(b))
    :yes = :global.register_name(:n, self())
    Node.list()
  end

  def idle, do: :ok

  def stays_apart(view), do: view.result.alice == {:ok, []}

  def not_both(view) do
    view.result.alice != {:ok, :yes} or view.result.bob != {:ok, :yes}
  end
end
