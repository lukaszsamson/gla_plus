# Laws that call helpers the compiler writes as process code
# (test/step103_law_helpers_test.exs).
#
# The helpers have a `send` on a path a law never takes (a function that
# a program and its law share, with a process to tell or `nil`): that
# makes them functions with steps for the compiler.
defmodule Fix.LawHelpers do
  def run(n) do
    send(self(), {:n, n})
    receive do: ({:n, m} -> for(i <- 1..m, do: i))
  end

  # a loop with a step in it, called from a place that is not a last call
  def count([], _tell, n), do: n

  def count([h | t], tell, n) do
    if tell, do: send(tell, {:item, h})
    count(t, tell, n + 1)
  end

  # ... that calls itself from a place that is not its last call
  def sum([], _tell), do: 0

  def sum([h | t], tell) do
    if tell, do: send(tell, {:item, h})
    h + sum(t, tell)
  end

  # a function with a step that is not small
  def describe(list, tell) do
    if tell, do: send(tell, {:list, list})

    kind =
      case list do
        [] -> :none
        [_] -> :one
        [_, _] -> :two
        [_, _, _] -> :three
        _ -> :many
      end

    first =
      case list do
        [a | _] when is_integer(a) and a > 0 -> {:positive, a}
        [a | _] when is_integer(a) -> {:other, a}
        [a | _] -> {:term, a}
        [] -> :nothing
      end

    last =
      case Enum.reverse(list) do
        [a | _] when is_integer(a) and a > 0 -> {:positive, a}
        [a | _] when is_integer(a) -> {:other, a}
        [a | _] -> {:term, a}
        [] -> :nothing
      end

    {kind, first, last, length(list), Enum.sum(list), Enum.max(list, fn -> 0 end)}
  end

  # a closure with a step, given to a function of a library
  def doubled(list, tell) do
    Enum.map(list, fn x ->
      if tell, do: send(tell, {:item, x})
      x * 2
    end)
  end

  def each(list, tell) do
    Enum.reduce(list, 0, fn x, acc ->
      if tell, do: send(tell, {:item, x})
      acc + x
    end)
  end

  defp items(view) do
    {:ok, list} = view.result.alice
    list
  end

  def counted(view), do: count(items(view), nil, 0) == 3
  def summed(view), do: sum(items(view), nil) + 0 == 6

  def described(view),
    do: describe(items(view), nil) == {:three, {:positive, 1}, {:positive, 3}, 3, 6, 3}

  def mapped(view), do: doubled(items(view), nil) == [2, 4, 6]
  def reduced(view), do: each(items(view), nil) == 6

  # a helper whose value is true or false: taken for the law's own value,
  # the law said the opposite of what it says
  def has?([], _x, _tell), do: false

  def has?([h | t], x, tell) do
    if tell, do: send(tell, {:item, h})
    h == x or has?(t, x, tell)
  end

  def no_four(view), do: not has?(items(view), 4, nil)
  def no_three(view), do: not has?(items(view), 3, nil)

  # (in every state: before alice has returned there is no list)
  def always(view) do
    case view.result.alice do
      {:ok, list} -> count(list, nil, 0) + sum(list, nil) + each(list, nil) == 15
      _ -> true
    end
  end

  def outcome(view) do
    list = items(view)

    {count(list, nil, 0), sum(list, nil), describe(list, nil), doubled(list, nil),
     each(list, nil)}
  end

  # a law that does send: that is not a function of the view
  def tells(view), do: count(items(view), self(), 0) == 3
end
