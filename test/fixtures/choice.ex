# Nondeterministic choice in scenario code.
defmodule Fix.Choice do
  def pick_two do
    a = GlaPlus.Model.choose([1, 2])
    b = GlaPlus.Model.choose([:x, :y])
    {a, b}
  end

  def nothing_to_choose(list), do: GlaPlus.Model.choose(list)
end
