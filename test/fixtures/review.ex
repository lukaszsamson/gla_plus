# Fixtures for regressions found in review.
defmodule Fix.Review do
  # x + 1 leaves a small integer range; on the BEAM this guard is true.
  def guard_overflow(x) when x + 1 > x, do: :bigger
  def guard_overflow(_), do: :fallback

  def send_to(dest), do: send(dest, :hello)
end

defmodule Fix.ReviewServer do
  use GenServer

  def init(:stop_now), do: {:stop, :normal}
  def init(state), do: {:ok, state}

  # a documented return form the kernel does not implement
  def handle_call(:continue, _from, state), do: {:reply, :ok, state, {:continue, :later}}
  def handle_call(:bye, _from, _state), do: {:stop, :normal, :bye, :final}
  def handle_call(:nonsense, _from, _state), do: :nonsense

  def handle_info(:hello, _state), do: {:noreply, :got_hello}
end

defmodule Fix.ReviewClient do
  def call(server, request), do: GenServer.call(server, request, :infinity)
end
