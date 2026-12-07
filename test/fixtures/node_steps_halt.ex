# A server that a process of another node stops between a message and
# its return (test/step105_node_steps_test.exs).
defmodule Fix.NodeStepsHalt do
  use GenServer
  def init(_), do: {:ok, :before}

  def handle_cast({:arm, client}, _state) do
    send(client, :armed)
    Process.flag(:trap_exit, true)
    {:noreply, :after}
  end

  def client(srv) do
    GenServer.cast(srv, {:arm, self()})
    receive do: (:armed -> :ok)
    GlaPlus.Node.stop(node(srv))
  end

  def seen(view), do: view.state.srv
end
