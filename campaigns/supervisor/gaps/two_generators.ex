defmodule SV.TwoGenerators do
  def flat(view), do: view.result.c1 == {:ok, [1, 2, 3]}
end
