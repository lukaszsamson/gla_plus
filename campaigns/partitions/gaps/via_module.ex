defmodule Campaign.ViaModule do
  # A call by {:via, module, name} where the module is not Registry.
  use GenServer
  def init(arg), do: {:ok, arg}
  def handle_call(:who, _from, state), do: {:reply, :here, state}

  def whereis_name(:the_server), do: Process.whereis(:via_module_server) || :undefined

  def run do
    {:ok, server} = GenServer.start_link(__MODULE__, :ok, name: :via_module_server)

    answer =
      try do
        GenServer.call({:via, __MODULE__, :the_server}, :who, :infinity)
      catch
        :exit, {:noproc, _} -> :noproc
      end

    :ok = GenServer.stop(server)
    answer
  end

  def here?(view), do: view.result.c1 in [:running, {:ok, :here}]
end
