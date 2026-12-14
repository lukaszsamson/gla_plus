# A counter that is busy between a bump and the rest that follows it,
# and the predicates of `cover:` of test/step116_cover_test.exs.
defmodule Fix.Cover.Counter do
  use GenServer

  def init(n), do: {:ok, %{n: n, busy: false}}

  def handle_call(:bump, _from, s), do: {:reply, :ok, %{s | n: s.n + 1, busy: true}}

  def handle_cast(:rest, s), do: {:noreply, %{s | busy: false}}
end

defmodule Fix.Cover do
  # a client: one bump, then the counter rests
  def bump(counter) do
    :ok = GenServer.call(counter, :bump)
    GenServer.cast(counter, :rest)
  end

  # finally: the counter counted n bumps
  def counted(view, n), do: view.state.counter.n == n

  # the counter was bumped (true from the bump to the end)
  def bumped(view), do: view.state.counter != nil and view.state.counter.n >= 1

  # the counter is busy (true between a bump and its rest only)
  def busy(view), do: view.state.counter != nil and view.state.counter.busy

  # the counter went beyond n (never, with n bumps or fewer)
  def over(view, n), do: view.state.counter != nil and view.state.counter.n > n

  def never(_view), do: false

  # a client that starts a timer and stays (keep_alive): with
  # max_timer_fires: 0 the timer never fires, and a pass is not exhaustive
  def later do
    Process.send_after(self(), :later, 10)
    :ok
  end

  # true while busy, raises once the counter has rested after a bump
  def raises_late(view) do
    case view.state.counter do
      nil -> false
      %{busy: true} -> true
      %{n: 0} -> false
      _ -> :erlang.error({:rested, view.state.counter.n})
    end
  end

  # :yes once there is a counter, which is no boolean
  def not_boolean(view), do: if(view.state.counter == nil, do: false, else: :yes)

  # a replica of test/fixtures/dist_laws.ex has these items
  def holds(view, replica, items) do
    case Map.get(view.state, replica) do
      nil -> false
      state -> state.items == items
    end
  end
end
