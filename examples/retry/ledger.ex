defmodule Example.Ledger do
  use GenServer

  def init(entries), do: {:ok, entries}

  # adds an entry, whoever asks and however often
  def handle_call({:add, amount}, _from, entries), do: {:reply, :ok, [amount | entries]}

  # adds an entry once for a request id: a request that comes again is
  # answered and not added
  def handle_call({:add, id, amount}, _from, entries) do
    if List.keymember?(entries, id, 0),
      do: {:reply, :ok, entries},
      else: {:reply, :ok, [{id, amount} | entries]}
  end
end

defmodule Example.Payer do
  # asks the ledger on the other node, and asks again when the node was
  # lost on the way
  def pay(ledger, request) do
    GenServer.call(ledger, request)
  catch
    :exit, {{:nodedown, _node}, _call} -> GenServer.call(ledger, request)
  end
end

defmodule Example.Network do
  # takes the link to the ledger's node away
  def cut(ledger) do
    true = Node.disconnect(node(ledger))
    :ok
  end
end

defmodule Example.LedgerLaws do
  # in every state: the one payment is in the ledger at most once
  # (the state is nil before init/1 has returned)
  def at_most_once(view), do: length(view.state.ledger || []) <= 1

  # what the ledger has added, for GlaPlus.Laws.at_most_once/2, which
  # says the same: GlaPlus.Laws.at_most_once({Example.LedgerLaws, :entries}, 1)
  def entries(view), do: view.state.ledger || []
end
