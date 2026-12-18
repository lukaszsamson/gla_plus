defmodule Fix.WriteLaws do
  use GenServer

  def init(mode), do: {:ok, {mode, []}}

  def handle_call({:write, id}, _from, {mode, entries}) do
    kept = if mode == :lose and id == :b, do: entries, else: [id | entries]
    {:reply, {:ok, id}, {mode, kept}}
  end

  def write(ledger, entries) do
    for entry <- entries do
      {:ok, id} = GenServer.call(ledger, {:write, entry})
      id
    end
  end

  def requested(_view), do: [:a, :b, :a]

  def entries(view) do
    case view.state.ledger do
      nil -> []
      {_mode, entries} -> entries
    end
  end

  def confirmed(view) do
    {:ok, ids} = view.result.writer
    ids
  end

  def restart(server) do
    send(server, {:write, self(), :a})

    receive do
      {:ack, id} ->
        :ok = GlaPlus.Node.stop(node(server))
        :ok = GlaPlus.Node.start(node(server))
        [id]
    end
  end

  def before_restart do
    receive do
      {:write, caller, id} -> send(caller, {:ack, id})
    end

    receive do: (:never -> :ok)
  end

  def recover(ids), do: ids

  def recovered(view) do
    {:ok, ids} = view.result.recovered
    ids
  end
end
