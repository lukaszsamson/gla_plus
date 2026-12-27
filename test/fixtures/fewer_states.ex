# Programs for test/step201_fewer_states_test.exs.
defmodule Fix.FewerStates do
  # In one step it goes back to where it was, or leaves.
  def chooser do
    case GlaPlus.Model.choose([1, 2]) do
      1 -> chooser()
      2 -> :left
    end
  end

  # Asks in vain until the other has answered.
  def poll(table) do
    case :ets.lookup(table, :flag) do
      [] -> poll(table)
      _ -> :seen
    end
  end

  def owner do
    table = :ets.new(:flags, [:public])
    spawn(fn -> :ets.insert(table, {:flag, 1}) end)
    poll(table)
  end

  # Two processes write the same thing, and the third is done when it is
  # there: the steps of the two lead to one state.
  def rivals do
    table = :ets.new(:flags, [:public])
    spawn(fn -> toggle(table) end)
    spawn(fn -> toggle(table) end)
    spawn(fn -> :ets.insert(table, {:flag, 1}) end)
    poll(table)
  end

  defp toggle(table) do
    :ets.insert(table, {:bit, 0})
    :ets.insert(table, {:bit, 1})
    toggle(table)
  end

  # Starts to serve only when it is told, and has work of its own for ever.
  def busy do
    send(self(), :work)
    busy_loop()
  end

  defp busy_loop do
    receive do
      :work ->
        send(self(), :work)
        busy_loop()

      :news ->
        :heard
    end
  end
end
