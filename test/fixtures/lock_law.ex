# A resource under a :global lock, one user of it on each node
# (test/step89_node_laws_test.exs).
defmodule Fix.LockLaw.User do
  use GenServer

  def init(mode), do: {:ok, {:out, mode}}

  # one attempt, as a leader election or a cron lock makes it: on every
  # node this one sees
  def handle_call(:enter, _from, {_, mode}) do
    nodes = [node() | Node.list()]

    if :global.set_lock({:resource, self()}, nodes, 0) do
      {:reply, true, {:in, mode}}
    else
      {:reply, false, {:out, mode}}
    end
  end

  # out first, then the lock is given back (:forgetful does not)
  def handle_call(:leave, _from, {:in, mode}),
    do: {:reply, :ok, {:out, mode}, {:continue, :release}}

  def handle_call(:leave, _from, state), do: {:reply, :ok, state}

  def handle_continue(:release, {:out, mode}) do
    if mode == :careful, do: :global.del_lock({:resource, self()}, [node() | Node.list()])
    {:noreply, {:out, mode}}
  end
end

defmodule Fix.LockLaw do
  @moduledoc false

  def enter(user), do: GenServer.call(user, :enter)

  def use(user) do
    if GenServer.call(user, :enter), do: GenServer.call(user, :leave)
    :ok
  end

  # the nodes lose each other, this side asks, and they find each other
  # again
  def apart(user, peer) do
    true = Node.disconnect(node(peer))
    got = GenServer.call(user, :enter)
    true = Node.connect(node(peer))
    got
  end

  @doc "The law: the two users are never in at once."
  def exclusive(view) do
    not (match?({:in, _}, view.state.ua) and match?({:in, _}, view.state.ub))
  end

  @doc "The same, of the states in which the nodes see each other."
  def exclusive_while_connected(view), do: not view.connected or exclusive(view)
end
