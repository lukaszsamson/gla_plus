defmodule Campaign.StaleEntry do
  # A request by a name of a Registry, or a dispatch to a topic, while the
  # process that has the name or the subscription goes away.
  use GenServer
  alias GlaPlus.Operation
  @registry Campaign.Index
  @name {:via, Registry, {@registry, :key}}

  def init(who), do: {:ok, who}
  def handle_call(:who, _from, who), do: {:reply, who, who}

  # The owner gives the name up and stays.
  def handle_call(:leave, _from, who) do
    :ok = Registry.unregister(@registry, :key)
    {:reply, :ok, who}
  end

  def run(how) when how in [:kill, :leave, :kept] do
    {:ok, _} = Registry.start_link(name: @registry, keys: :unique)
    {:ok, first} = GenServer.start(__MODULE__, :first, name: @name)
    parent = self()

    spawn(fn ->
      case how do
        :kill -> kill(first)
        _ -> :ok = GenServer.call(first, :leave, :infinity)
      end

      {:ok, _} = GenServer.start(__MODULE__, :next, name: @name)
      send(parent, :changed)
    end)

    during = ask(@name)
    receive do: (:changed -> :ok)
    # (:kept, the control: the caller has the pid from before)
    {during, ask(if how == :kept, do: first, else: @name)}
  end

  # A subscriber that ends, or leaves the topic and stays.
  def run(how) when how in [:subscriber_killed, :subscriber_left] do
    {:ok, _} = Registry.start_link(name: @registry, keys: :duplicate)
    parent = self()

    subscriber =
      spawn(fn ->
        {:ok, _} = Registry.register(@registry, :key, :one)
        send(parent, :subscribed)

        receive do: (:leave -> :ok)
        :ok = Registry.unregister(@registry, :key)
        send(parent, :gone)
        receive do: (:never -> :ok)
      end)

    receive do: (:subscribed -> :ok)

    case how do
      :subscriber_killed ->
        kill(subscriber)

      :subscriber_left ->
        send(subscriber, :leave)
        receive do: (:gone -> :ok)
    end

    Operation.begin({:ask, :key})
    entries = Registry.lookup(@registry, :key)
    for {pid, _} <- entries, do: send(pid, :event)
    Operation.finish()
    length(entries)
  end

  defp kill(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
  end

  defp ask(server) do
    Operation.begin({:ask, :key})

    answer =
      try do
        GenServer.call(server, :who, :infinity)
      catch
        :exit, {:noproc, _} -> :nobody
        :exit, {:killed, _} -> :killed
      end

    Operation.finish()
    answer
  end

  # The entries that the registry has for the key, in its tables.
  def owners(view) do
    for {_table, rows} <- :maps.to_list(view.tables),
        {:key, {pid, _value}} <- rows,
        do: {:key, pid}
  end

  def ends(view, results), do: view.result.c1 == {:ok, results}
end
