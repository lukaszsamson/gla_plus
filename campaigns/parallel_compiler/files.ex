defmodule Campaign.CompilerFiles do
  # The wait for C may be released only after the second definition in
  # file :pair. In :hard, the later definition is itself behind that wait.
  def program(:pair), do: [{:defmodule, ModA, []}, {:defmodule, ModC, []}]
  def program(:consumer), do: [{:defmodule, ModB, [{ModC, :hard}]}]
  def program(:hard), do: [{:defmodule, ModA, [{ModB, :hard}]}, {:defmodule, ModC, []}]
  def program(:soft), do: [{:defmodule, ModA, [{ModB, :soft}]}, {:defmodule, ModC, []}]
  def program(:first), do: [{:defmodule, ModA, [{ModB, :hard}]}]
  def program(:last), do: [{:defmodule, ModC, []}]

  def compiled(view), do: view.result.c1 == {:ok, {:ok, [ModA, ModB, ModC]}}
  def rejected(view), do: match?({:ok, {:error, [_ | _]}}, view.result.c1)

  def cases do
    [
      later: {[:consumer, :pair], 2, :compiled},
      hard: {[:consumer, :hard], 2, :rejected},
      soft: {[:consumer, :soft], 2, :compiled},
      chain: {[:first, :consumer, :last], 2, :compiled}
    ]
  end
end
