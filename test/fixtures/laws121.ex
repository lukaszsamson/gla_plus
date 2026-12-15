# What the laws of step 121 are told to look at, and the callers they
# are tried on (test/step121_laws_test.exs). The registries are
# Fix.DistLaws.Names, the counter is Fix.RemoteCall.Counter.
defmodule Fix.Laws121 do
  ## agreed_owner: who a registry names for a key

  def owner(view, registry, key), do: Map.get(view.state[registry].names, key)

  # (for converges/3, which gives the instance only)
  def key_owner(view, registry), do: Map.get(view.state[registry].names, :key)

  # (for exactly_one/3 asked of one registry: it names this client)
  def named?(view, {registry, client}),
    do: Map.get(view.state[registry].names, :key) == Map.get(view.pids, client)

  ## at_most_once: what the counter has counted (nil before init/1)

  def counted(view), do: view.state.counter || 0

  # the requests as the caller made them: one id, also when it was sent twice
  def asked(_view), do: [:r1, :r1]

  ## answered_agrees: what a caller came to know

  def outcome(view, caller) do
    case Map.get(view.result, caller) do
      {:ok, {:ok, n}} -> {:answered, {:counted, n}}
      {:ok, :not_counted} -> {:answered, :not_counted}
      {:ok, {:exit, _nodedown_or_timeout}} -> :unknown
      _ -> :pending
    end
  end

  def agrees?(view, _caller, {:counted, n}), do: counted(view) >= n
  def agrees?(view, _caller, :not_counted), do: counted(view) == 0

  # an outcome function written wrong: the result as it is
  def raw(view, caller), do: Map.get(view.result, caller)

  ## the callers

  # told nodedown, it takes the increment for not made
  def denies(counter) do
    case Fix.RemoteCall.asks_once(counter) do
      {:exit, {:nodedown, _node}} -> :not_counted
      other -> other
    end
  end

  # a call with a time; :again asks once more when the time is over
  def hurries(counter, again) do
    case timed(counter) do
      {:exit, :timeout} when again == :again -> timed(counter)
      first -> first
    end
  end

  defp timed(counter) do
    {:ok, GenServer.call(counter, :inc, 50)}
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exit, reason}
  end
end
