defmodule GlaPlus.Step185ImproperOrderTest do
  @moduledoc """
  Step 185. The order of a proper list and an improper list that begins with
  it. `[] < [:a | :b]` did not end in the model: with nothing left of the
  proper list, the comparison of `[]` with the rest of the improper one came
  back to itself. Each expression here is run on the BEAM and in the model.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000

  @helpers ~S'''
    def v(x), do: Process.get(:no_such_key, x)
  '''

  test "a proper list against an improper list that begins with it" do
    sources =
      [
        ~S'v([]) < v([:a | :b])',
        ~S'v([:a | :b]) < v([])',
        ~S'v([1]) < v([1, 2 | 3])',
        ~S'v([1, 2 | 3]) < v([1])',
        ~S'v([1, 2]) < v([1, 2 | 3])',
        ~S'v([1 | 2]) < v([1, 2 | 3])',
        ~S'v([1, 2 | 3]) < v([1 | 2])',
        ~S'v([1 | "b"]) < v([1, 2 | 3])',
        ~S'v([1, 2 | 3]) < v([1 | "b"])',
        ~S'v([1, 2 | 3]) == v([1, 2 | 3])',
        ~S'{max(v([1]), v([1, 2 | 3])), min(v([1]), v([1, 2 | 3]))}',
        ~S'Enum.sort([v([1 | 2]), v([]), v([1, 2 | 3]), v([1]), v([1, 2])])'
      ]
      |> Enum.map(&("isolated(fn -> " <> &1 <> " end)"))

    assert Fuzz.Proc.compare(sources, helpers: @helpers) == Enum.map(sources, fn _ -> :same end)
  end
end
