# Servers whose argument names a server that is listed later, for the
# replay of step 182.
defmodule Fix.Forward.Store do
  use GenServer

  def init(n), do: {:ok, n}
  def handle_call(:read, _from, n), do: {:reply, n, n}
  def handle_call({:write, n}, _from, _old), do: {:reply, :ok, n}
end

# Reads the store once, in init/1, and answers from what it has then:
# what that is depends on when its init/1 runs.
defmodule Fix.Forward.Cache do
  use GenServer

  def init(store), do: {:ok, {store, GenServer.call(store, :read)}}
  def handle_call(:read, _from, {_store, n} = state), do: {:reply, n, state}
end

# A server and a state machine that each have the other's pid and ask it
# before they answer. Asked at the same time they wait for each other.
defmodule Fix.Forward.Server do
  use GenServer

  def init(peer), do: {:ok, peer}
  def handle_call(:ping, _from, peer), do: {:reply, :pong, peer}
  def handle_call(:ask, _from, peer), do: {:reply, GenServer.call(peer, :ping), peer}
end

defmodule Fix.Forward.Machine do
  @behaviour :gen_statem

  def callback_mode, do: :handle_event_function
  def init(peer), do: {:ok, :on, peer}

  def handle_event({:call, from}, :ping, :on, _peer),
    do: {:keep_state_and_data, [{:reply, from, :pong}]}

  def handle_event({:call, from}, :ask, :on, peer),
    do: {:keep_state_and_data, [{:reply, from, GenServer.call(peer, :ping)}]}
end

# Refuses to start when the store has been written to.
defmodule Fix.Forward.Picky do
  use GenServer

  def init(store) do
    case GenServer.call(store, :read) do
      0 -> {:ok, store}
      n -> {:stop, {:written, n}}
    end
  end
end

defmodule Fix.Forward do
  def write(store), do: GenServer.call(store, {:write, 1})
  def read(cache), do: GenServer.call(cache, :read)
  def ask(peer), do: GenServer.call(peer, :ask)

  # properties of the end
  def not_stale(view), do: not match?({_, 0}, view.state.cache)
  def not_fresh(view), do: not match?({_, 1}, view.state.cache)
end
