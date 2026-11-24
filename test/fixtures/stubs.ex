# Code that reads the clock and a unique integer: neither exists in the
# model, so a scenario replaces them.
defmodule Fix.Clocked do
  def stamp(tag), do: {tag, System.system_time(:millisecond), fresh()}

  defp fresh, do: :erlang.unique_integer([:positive])
end

# What the scenario puts in their place. A stub is ordinary Elixir and may
# leave a decision to the model checker.
defmodule Fix.ClockStub do
  def system_time(:millisecond), do: 0
  def fresh, do: 7
  def early_or_late(:millisecond), do: GlaPlus.Model.choose([10, 20])
end
