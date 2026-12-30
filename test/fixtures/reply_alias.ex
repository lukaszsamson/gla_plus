defmodule Fix.ReplyAlias do
  use GenServer

  def init(mode), do: {:ok, mode}

  def run(a, b), do: GenServer.call(a, {:start, b}, :infinity)

  def handle_call({:start, b}, _, state) do
    {:reply, GenServer.call(b, :ask, 5000), state}
  end

  def handle_call(:ask, {a, [:alias | ref] = tag}, mode) do
    # The bare reference is a different tag. With the full alias the
    # destination is the alias owner, even if the pid was replaced.
    case mode do
      :alias -> GenServer.reply({self(), tag}, :right)
      _ -> GenServer.reply({a, ref}, :wrong)
    end

    if mode == :bare, do: GenServer.reply({a, tag}, :right)
    :ok = GenServer.call(a, :back, :infinity)
    {:noreply, mode}
  end

  def handle_call(:back, _, state), do: {:reply, :ok, state}
end
