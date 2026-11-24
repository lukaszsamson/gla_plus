# Pure functions for differential testing: the BEAM result must equal what
# the compiled TLA+ evaluates to.
defmodule Fix.Pure do
  def classify(n) when is_integer(n) and n > 2, do: :big
  def classify(n) when is_integer(n), do: :small
  def classify({:pair, a, b}), do: {:sum, a + b}
  def classify([h | _]), do: {:head, h}
  def classify(_), do: :other

  def arith(a, b) do
    x = a * 2 - b
    if x >= 3, do: {:hi, x}, else: {:lo, -x}
  end

  def nested(t) do
    case t do
      {:ok, {:val, v}} when v == 1 or v == 2 -> v + 1
      {:ok, other} -> {:wrapped, other}
      :error -> [:failed, :again]
    end
  end

  def crash(x), do: x + 1

  def badmatch(t) do
    {:ok, v} = t
    v
  end

  def guard_error(x) when hd(x) == 1, do: :first_is_one
  def guard_error(_), do: :guard_failed_quietly

  def maps(m) do
    m2 = Map.put(m, :b, 2)
    %{a: a} = m2
    %{m2 | a: a + 1}
  end

  def div_rem(a, b), do: div(a, b)

  def helper_chain(x), do: double(x) |> inc()
  defp double(x), do: x * 2
  defp inc(x), do: x + 1
end
