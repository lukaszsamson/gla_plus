# Floats, as the model has them: exact fractions. Each result here is one
# a double has exactly, or one that rounding does not touch.
defmodule Fix.Floats do
  def arith(a \\ 1, b \\ 2, h \\ 0.5) do
    {a / b, 3 / b + h, 0.25 * 4, trunc(7 / b), round(2.5 * a), round(-2.5 * a), floor(-h),
     ceil(0.2 * a), a == 1.0, a === 1.0, 1.0 < b, max(a, 1.5), abs(-h), is_float(a / 1),
     is_float(a), is_number(h), a * 1.0, -h, h - 1, 1.5 == 3 / b}
  end

  # the kind of arithmetic servers do with floats: a part of an interval
  def interval(n \\ 1500) do
    {trunc(n * 0.25), trunc(n * 0.9), round(n / 3), n / 4 > 200, n * 0.5 == 750, div(n, 4)}
  end

  def compare(x \\ 0.1) do
    cond do
      x < 0 -> :negative
      x >= 1 -> :big
      x > 0.05 -> :some
      true -> :little
    end
  end

  def in_terms(h \\ 0.5) do
    m = %{h => :half, 1 => :one}

    {Map.get(m, 0.5), Map.get(m, 1.0), [h, 1] == [0.5, 1], Enum.sort([2, 1.5, 1, h]),
     Enum.sum([h, h, 1])}
  end

  def not_a_number(x \\ :a) do
    try do
      x / 2
    rescue
      ArithmeticError -> :badarith
    end
  end

  def by_zero(x \\ 0) do
    try do
      1 / x
    rescue
      ArithmeticError -> :badarith
    end
  end
end
