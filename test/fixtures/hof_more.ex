# Closures with effects handed to library functions that go through the
# Enumerable protocol or that the compiler rewrites over a list of pairs.
defmodule Fix.HofMore do
  defp drain(acc) do
    receive do
      m -> drain([m | acc])
    after
      0 -> Enum.sort(acc)
    end
  end

  def maps_fold do
    me = self()

    n =
      :maps.fold(
        fn k, v, acc ->
          send(me, {k, v})
          acc + v
        end,
        0,
        %{a: 1, b: 2}
      )

    {n, drain([])}
  end

  def maps_map do
    me = self()

    m =
      :maps.map(
        fn k, v ->
          send(me, k)
          v * 2
        end,
        %{a: 1, b: 2}
      )

    {m, drain([])}
  end

  def reduce_while do
    me = self()

    r =
      Enum.reduce_while([1, 2, 3], 0, fn x, acc ->
        send(me, x)
        if x < 2, do: {:cont, acc + x}, else: {:halt, acc}
      end)

    {r, drain([])}
  end

  def map_update do
    me = self()

    m =
      Map.update(%{a: 1}, :a, 0, fn v ->
        send(me, v)
        v + 1
      end)

    {m, drain([])}
  end

  def find do
    me = self()

    r =
      Enum.find([1, 2, 3], fn x ->
        send(me, x)
        x > 1
      end)

    {r, drain([])}
  end

  def filter_map do
    me = self()

    r =
      [1, 2, 3]
      |> Enum.filter(fn x ->
        send(me, {:f, x})
        x > 1
      end)
      |> Enum.flat_map(fn x ->
        send(me, {:m, x})
        [x, x]
      end)

    {r, drain([])}
  end
end
