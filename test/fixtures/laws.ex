# Properties written in Elixir, and the checks asked for by name.
defmodule Fix.Laws.Counter do
  use GenServer

  def init(n), do: {:ok, n}
  def handle_call(:read, _from, n), do: {:reply, n, n}
  def handle_call({:write, value}, _from, _n), do: {:reply, :ok, value}
  def handle_call(:inc, _from, n), do: {:reply, :ok, n + 1}
  def handle_info(_, n), do: {:noreply, n}
end

defmodule Fix.Laws.Client do
  def increment(counter) do
    n = GenServer.call(counter, :read)
    GenServer.call(counter, {:write, n + 1})
  end

  def increment_atomically(counter), do: GenServer.call(counter, :inc)

  def set(counter, value), do: GenServer.call(counter, {:write, value})

  # leaves a message in its own mailbox
  def leaves_message, do: send(self(), :late)

  def takes_message do
    send(self(), :late)
    receive do: (:late -> :ok)
  end

  # starts a process that waits for ever / that is told to stop
  def starts_waiter(stop?) do
    pid = spawn(fn -> receive do: (:stop -> :ok) end)
    if stop?, do: send(pid, :stop)
    :ok
  end

  def monitors(counter, demonitor?) do
    ref = Process.monitor(counter)
    if demonitor?, do: Process.demonitor(ref)
    :ok
  end

  def starts_timer(cancel?) do
    ref = Process.send_after(self(), :tick, 1000)
    if cancel?, do: Process.cancel_timer(ref)
    :ok
  end
end

defmodule Fix.Laws.Props do
  # in every state: the counter is never more than the number of clients
  # (a server that has not returned from init/1 yet has the state nil)
  def bounded(view),
    do: view.state.counter == nil or view.state.counter <= map_size(view.result) - 1

  # in every state (and false in one): the counter is never 1
  def never_one(view), do: view.state.counter != 1

  # when a run has ended: every increment that returned was counted
  def no_lost(view) do
    returned = Enum.count(view.result, fn {_name, r} -> match?({:ok, _}, r) end)
    view.state.counter == returned
  end

  def counter(view), do: view.state.counter

  # the abstract counter's variable (0 before the server has started)
  def count(view), do: view.state.counter || 0

  def shape(view) do
    view.alive.counter and is_list(view.messages.alice) and view.result.counter == :running and
      is_boolean(view.finished)
  end

  def raises(view), do: view.state.nobody == 0
  def maybe(_view), do: :maybe
  def sends(_view), do: send(self(), :x) == :x
end

# A server that remembers who joined: with and without a monitor.
defmodule Fix.Laws.Room do
  use GenServer

  def init(monitor?), do: {:ok, {monitor?, []}}

  # (kept in the tail of an improper list, in a closure)
  def handle_call({:keep, how}, {pid, _}, {monitor?, _}) do
    kept =
      case how do
        :tail -> [:saved | pid]
        :head -> [pid | :saved]
        :closure -> fn -> pid end
      end

    {:reply, :ok, {monitor?, kept}}
  end

  def handle_call(:join, {pid, _}, {monitor?, members}) do
    if monitor?, do: Process.monitor(pid)
    {:reply, :ok, {monitor?, [pid | members]}}
  end

  def handle_info({:DOWN, _, :process, pid, _}, {monitor?, members}),
    do: {:noreply, {monitor?, List.delete(members, pid)}}

  def join(room), do: GenServer.call(room, :join)
  def keep(room, how), do: GenServer.call(room, {:keep, how})
end

# A server with no handle_info/2 of its own, and who writes to it.
defmodule Fix.Laws.Quiet do
  use GenServer
  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}

  def talk(server, how) do
    if how == :send, do: send(server, :hello)
    GenServer.call(server, :get)
  end
end
